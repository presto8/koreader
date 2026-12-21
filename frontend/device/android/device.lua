local A, android = pcall(require, "android")  -- luacheck: ignore
local Event = require("ui/event")
local Geom = require("ui/geometry")
local Generic = require("device/generic/device")
local UIManager
local ffi = require("ffi")
local bit = require("bit")
local C = ffi.C
local FFIUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = FFIUtil.template

local function yes() return true end
local function no() return false end

local function getCodename()
    local api = android.app.activity.sdkVersion
    local codename = ""

    if api > 30 then
        codename = "S"
    elseif api == 30 then
        codename = "R"
    elseif api == 29 then
        codename = "Q"
    elseif api == 28 then
        codename = "Pie"
    elseif api == 27 or api == 26 then
        codename = "Oreo"
    elseif api == 25 or api == 24 then
        codename = "Nougat"
    elseif api == 23 then
        codename = "Marshmallow"
    elseif api == 22 or api == 21 then
        codename = "Lollipop"
    elseif api == 19 then
        codename = "KitKat"
    elseif api < 19 and api >= 16 then
        codename = "Jelly Bean"
    elseif api < 16 and api >= 14 then
        codename = "Ice Cream Sandwich"
    end

    return codename
end

-- third-party app support
local external = require("device/thirdparty"):new{
    dicts = {
        { "Aard2", "Aard2", false, "itkach.aard2", "aard2" },
        { "Alpus", "Alpus", false, "com.ngcomputing.fora.android", "search" },
        { "ColorDict", "ColorDict", false, "com.socialnmobile.colordict", "send" },
        { "DictTango", "DictTango", false, "cn.jimex.dict", "send" },
        { "Eudic", "Eudic", false, "com.eusoft.eudic", "send" },
        { "EudicPlay", "Eudic (Google Play)", false, "com.qianyan.eudic", "send" },
        { "Fora", "Fora Dict", false, "com.ngc.fora", "search" },
        { "ForaPro", "Fora Dict Pro", false, "com.ngc.fora.android", "search" },
        { "GoldenFree", "GoldenDict Free", false, "mobi.goldendict.android.free", "send" },
        { "GoldenPro", "GoldenDict Pro", false, "mobi.goldendict.android", "send" },
        { "Kiwix", "Kiwix", false, "org.kiwix.kiwixmobile", "text" },
        { "KiwixStandalone", "Kiwix (F-Droid)", false, "org.kiwix.kiwixmobile.standalone", "text" },
        { "LookUp", "Look Up", false, "gaurav.lookup", "send" },
        { "LookUpPro", "Look Up Pro", false, "gaurav.lookuppro", "send" },
        { "Mdict", "Mdict", false, "cn.mdict", "send" },
        { "OSS-Dict", "OSS-Dict", false, "com.akylas.aard2", "send" },
        { "QuickDic", "QuickDic", false, "de.reimardoeffinger.quickdic", "quickdic" },
        { "wuDict", "wuDict", false, "com.legbehindneck.wudict", "text" },
    },
    check = function(self, app)
        return android.isPackageEnabled(app)
    end,
}

local Device = Generic:extend{
    isAndroid = yes,
    model = android.prop.product,
    hasKeys = yes,
    hasDPad = no,
    hasSeamlessWifiToggle = no, -- Requires losing focus to the sytem's network settings and user interaction
    hasExitOptions = no,
    hasEinkScreen = function() return android.isEink() end,
    hasColorScreen = android.isColorScreen() and yes or no,
    hasFrontlight = android.hasLights,
    hasNaturalLight = android.isWarmthDevice,
    canRestart = no,
    canSuspend = no,
    firmware_rev = android.app.activity.sdkVersion,
    home_dir = android.getExternalStoragePath(),
    display_dpi = android.lib.AConfiguration_getDensity(android.app.config),
    isHapticFeedbackEnabled = yes,
    isDefaultFullscreen = function() return android.app.activity.sdkVersion >= 19 end,
    hasClipboard = yes,
    hasOTAUpdates = android.ota.isEnabled,
    hasOTARunning = function() return android.ota.isRunning end,
    hasFastWifiStatusQuery = yes,
    hasSystemFonts = yes,
    canOpenLink = yes,
    openLink = function(self, link)
        if not link or type(link) ~= "string" then return end
        return android.openLink(link)
    end,
    canImportFiles = function() return android.app.activity.sdkVersion >= 19 end,
    hasExternalSD = function() return android.getExternalSdPath() end,
    importFile = function(path) android.importFile(path) end,
    canShareText = yes,
    doShareText = function(self, text, reason, title, mimetype)
        android.sendText(text, reason, title, mimetype)
    end,

    canExternalDictLookup = yes,
    getExternalDictLookupList = function() return external.dicts end,
    doExternalDictLookup = function (self, text, method, callback)
        external.when_back_callback = callback
        local _, app, action = external:checkMethod("dict", method)
        if action then
            android.dictLookup(text, app, action)
        end
    end,
}

function Device:otaModel()
    -- "x86", "x64", "arm", "arm64", "ppc", "mips" or "mips64".
    local arch = jit.arch
    local model
    if arch == "arm64" then
        model = "android-arm64"
    elseif arch == "x86" then
        model = "android-x86"
    elseif arch == "x64" then
        model = "android-x86_64"
    else
        model = "android"
    end
    return model, "link"
end

function Device:init()
    -- scoped storage: patch realpath/io.open for /saf paths before other modules cache them
    if self:_initSafShim() then
        -- books live in library folders; the app's own folder is only for settings
        self.home_dir = "/saf"
    end
    self.screen = require("ffi/framebuffer_android"):new{device = self, debug = logger.dbg}
    self.powerd = require("device/android/powerd"):new{device = self}

    local event_map = dofile("frontend/device/android/event_map.lua")

    self.input = require("device/input"):new{
        device = self,
        event_map = event_map,
        handleMiscEv = function(this, ev)
            logger.dbg("Android application event", ev.code)
            if ev.code == C.APP_CMD_SAVE_STATE then
                UIManager:broadcastEvent(Event:new("FlushSettings"))
            elseif ev.code == C.APP_CMD_DESTROY then
                UIManager:quit()
            elseif ev.code == C.APP_CMD_GAINED_FOCUS
                or ev.code == C.APP_CMD_INIT_WINDOW
                or ev.code == C.APP_CMD_WINDOW_REDRAW_NEEDED then
                this.device.screen:_updateWindow()
            elseif ev.code == C.APP_CMD_LOST_FOCUS
                or ev.code == C.APP_CMD_TERM_WINDOW then
                this.device.input:resetState()
            elseif ev.code == C.APP_CMD_CONFIG_CHANGED then
                -- orientation and size changes
                if android.screen.width ~= android.getScreenWidth()
                or android.screen.height ~= android.getScreenHeight() then
                    this.device.screen:resize()
                    local new_size = this.device.screen:getSize()
                    logger.info("Resizing screen to", new_size)
                    local FileManager = require("apps/filemanager/filemanager")
                    UIManager:broadcastEvent(Event:new("SetDimensions", new_size))
                    UIManager:broadcastEvent(Event:new("ScreenResize", new_size))
                    UIManager:broadcastEvent(Event:new("RedrawCurrentPage"))
                    if FileManager.instance then
                        FileManager.instance:reinit(FileManager.instance.path,
                            FileManager.instance.focused_file)
                    end
                end
                -- to-do: keyboard connected, disconnected
            elseif ev.code == C.APP_CMD_RESUME then
                if not android.prop.brokenLifecycle then
                    UIManager:broadcastEvent(Event:new("Resume"))
                end
                if external.when_back_callback then
                    external.when_back_callback()
                    external.when_back_callback = nil
                end

                if android.ota.isPending then
                    UIManager:scheduleIn(0.1, self.install)
                else
                    local new_file = android.getIntent()
                    if new_file ~= nil and lfs.attributes(new_file, "mode") == "file" then
                        -- we cannot blit to a window here since we have no focus yet.
                        local InfoMessage = require("ui/widget/infomessage")
                        local BD = require("ui/bidi")
                        UIManager:scheduleIn(0.1, function()
                            UIManager:show(InfoMessage:new{
                                text = T(_("Opening file '%1'."), BD.filepath(new_file)),
                                timeout = 0.0,
                            })
                        end)
                        UIManager:scheduleIn(0.2, function()
                            require("apps/reader/readerui"):doShowReader(new_file)
                        end)
                    else
                        -- scoped storage: a document picked with the system picker?
                        local saf_fd, saf_name
                        if android.getPendingSafDocument then
                            saf_fd, saf_name = android.getPendingSafDocument()
                        end
                        if saf_fd then
                            local saf_path = Device:registerSafDocument(saf_fd, saf_name)
                            if saf_path then
                                UIManager:scheduleIn(0.2, function()
                                    require("apps/reader/readerui"):showReader(saf_path)
                                end)
                            end
                            return
                        end
                        -- scoped storage: a library folder was just added or removed?
                        if android.consumeLibraryChanged and android.consumeLibraryChanged() then
                            local FileManager = require("apps/filemanager/filemanager")
                            local ReaderUI = require("apps/reader/readerui")
                            UIManager:scheduleIn(0.5, function()
                                if ReaderUI.instance then
                                    ReaderUI.instance:onClose()
                                end
                                if FileManager.instance then
                                    FileManager.instance.file_chooser:changeToPath("/saf")
                                else
                                    FileManager:showFiles("/saf")
                                end
                            end)
                            return
                        end
                        -- check if we're resuming from importing content.
                        local content_path = android.getLastImportedPath()
                        if content_path ~= nil then
                            local FileManager = require("apps/filemanager/filemanager")
                            UIManager:scheduleIn(0.5, function()
                                if FileManager.instance then
                                    FileManager.instance:onRefresh()
                                else
                                    FileManager:showFiles(content_path)
                                end
                            end)
                        end
                    end
                end
            elseif ev.code == C.APP_CMD_PAUSE then
                if not android.prop.brokenLifecycle then
                    UIManager:broadcastEvent(Event:new("RequestSuspend"))
                end
            elseif ev.code == C.AEVENT_POWER_CONNECTED then
                UIManager:broadcastEvent(Event:new("Charging"))
            elseif ev.code == C.AEVENT_POWER_DISCONNECTED then
                UIManager:broadcastEvent(Event:new("NotCharging"))
            elseif ev.code == C.AEVENT_DOWNLOAD_COMPLETE then
                android.ota.isRunning = false
                if android.isResumed() then
                    self:install()
                else
                    android.ota.isPending = true
                end
            end
        end,
        hasClipboardText = function()
            return android.hasClipboardText()
        end,
        getClipboardText = function()
            return android.getClipboardText()
        end,
        setClipboardText = function(text)
            return android.setClipboardText(text)
        end,
    }

    -- disable translation for specific models, where media keys follow gravity, see https://github.com/koreader/koreader/issues/12423
    local models = {
        go7 = true,
        gocolor7 = true,
        gocolor7_2 = true,
        hibreak = true,
        moaanmix7 = true,
        ["tab-executive"] = true,
        xiaomi_reader = true,
    }

    if models[android.prop.model] then
        self.input:disableRotationMap()
    end

    -- check if we have a keyboard
    if android.lib.AConfiguration_getKeyboard(android.app.config)
       == C.ACONFIGURATION_KEYBOARD_QWERTY
    then
        self.hasKeyboard = yes
    end
    -- check if we have a touchscreen
    if android.lib.AConfiguration_getTouchscreen(android.app.config)
       ~= C.ACONFIGURATION_TOUCHSCREEN_NOTOUCH
       or android.prop.brokenTouchReport
    then
        self.isTouchDevice = yes
    end

    -- check if we use custom timeouts
    if android.needsWakelocks() then
        android.timeout.set(C.AKEEP_SCREEN_ON_ENABLED)
    else
        local timeout = G_reader_settings:readSetting("android_screen_timeout")
        if timeout then
            if timeout == C.AKEEP_SCREEN_ON_ENABLED
                or timeout > C.AKEEP_SCREEN_ON_DISABLED
                and android.settings.hasPermission("settings")
            then
                android.timeout.set(timeout)
            end
        end
    end

    -- check if we disable fullscreen support
    if G_reader_settings:isTrue("disable_android_fullscreen") then
        self:toggleFullscreen()
    end

    -- check if we allow haptic feedback in spite of system settings
    if G_reader_settings:isTrue("haptic_feedback_override") then
        android.setHapticOverride(true)
    end

    -- check if we ignore volume keys and then they're forwarded to system services.
    if G_reader_settings:isTrue("android_ignore_volume_keys") then
        android.setVolumeKeysIgnored(true)
    end

    -- check if we ignore the back button completely
    if G_reader_settings:isTrue("android_ignore_back_button") then
        android.setBackButtonIgnored(true)
    end

    Generic.init(self)
end

function Device:UIManagerReady(uimgr)
    UIManager = uimgr
end

function Device:initNetworkManager(NetworkMgr)
    function NetworkMgr:turnOnWifi(complete_callback)
        android.openWifiSettings()
        if complete_callback then
            complete_callback()
        end
    end
    function NetworkMgr:turnOffWifi(complete_callback)
        android.openWifiSettings()
        if complete_callback then
            complete_callback()
        end
    end

    function NetworkMgr:openSettings()
        android.openWifiSettings()
    end

    function NetworkMgr:isConnected()
        local ok = android.getNetworkInfo()
        ok = tonumber(ok)
        if not ok then return false end
        return ok == 1
    end
    NetworkMgr.isWifiOn = NetworkMgr.isConnected
end

function Device:performHapticFeedback(type)
    android.hapticFeedback(C["AHAPTIC_"..type])
end

function Device:setIgnoreInput(enable)
    logger.dbg("android.setIgnoreInput", enable)
    android.setIgnoreInput(enable)
end

function Device:retrieveNetworkInfo()
    local ok, type = android.getNetworkInfo()
    ok, type = tonumber(ok), tonumber(type)
    if not ok or not type or type == C.ANETWORK_NONE then
        return _("Not connected")
    else
        if type == C.ANETWORK_WIFI then
            return _("Connected to Wi-Fi")
        elseif type == C.ANETWORK_MOBILE then
            return _("Connected to mobile data network")
        elseif type == C.ANETWORK_ETHERNET then
            return _("Connected to Ethernet")
        end
    end
end

function Device:setViewport(x, y, w, h)
    logger.info(string.format("Switching viewport to new geometry [x=%d,y=%d,w=%d,h=%d]", x, y, w, h))
    local viewport = Geom:new{x=x, y=y, w=w, h=h}
    self.screen:setViewport(viewport)
end

-- fullscreen

-- to-do: implement fullscreen toggle in API19+
local function canToggleFullscreen()
    local api = android.app.activity.sdkVersion
    return api < 19, api
end

-- toggle fullscreen API 19+
function Device:_toggleFullscreenImmersive()
    logger.dbg("ignoring fullscreen toggle, reason: always in immersive mode")
end

-- toggle fullscreen API 17-18
function Device:_toggleFullscreenLegacy()
    local width = android.getScreenWidth()
    local height = android.getScreenHeight()
    -- NOTE: Since we don't do HW rotation here, this should always match width
    local available_width = android.getScreenAvailableWidth()
    local available_height = android.getScreenAvailableHeight()

    local is_fullscreen = android.isFullscreen()
    android.setFullscreen(not is_fullscreen)
    G_reader_settings:saveSetting("disable_android_fullscreen", is_fullscreen)

    self.fullscreen = android.isFullscreen()
    if self.fullscreen then
        self:setViewport(0, 0, width, height)
    else
        self:setViewport(0, 0, available_width, available_height)
    end
end

-- toggle fullscreen API 14-16
function Device:_toggleStatusBarVisibility()
    local is_fullscreen = android.isFullscreen()
    android.setFullscreen(not is_fullscreen)
    logger.dbg(string.format("requesting fullscreen: %s", not is_fullscreen))
    local width = android.getScreenWidth()
    local height = android.getScreenHeight()
    local statusbar_height = android.getStatusBarHeight()
    local new_height = height - statusbar_height

    local Input = require("device/input")
    if not is_fullscreen and self.viewport then
        statusbar_height = 0
        -- reset touchTranslate to normal
        -- (since we don't setup any hooks besides the viewport one,
        -- (we can just reset the hook to the default NOP instead of piling on +/- translations...)
        self.input.eventAdjustHook = Input.eventAdjustHook
    end

    local viewport = Geom:new{x=0, y=statusbar_height, w=width, h=new_height}
    logger.info(string.format("Switching viewport to new geometry [x=%d,y=%d,w=%d,h=%d]",
        0, statusbar_height, width, new_height))

    self.screen:setViewport(viewport)
    if is_fullscreen and self.viewport and self.viewport.y ~= 0 then
        self.input:registerEventAdjustHook(
            self.input.adjustTouchTranslate,
            {x = 0 - self.viewport.x, y = 0 - self.viewport.y}
        )
    end

    self.fullscreen = is_fullscreen
end

function Device:isAlwaysFullscreen()
    return not canToggleFullscreen()
end

function Device:toggleFullscreen()
    local is_fullscreen = android.isFullscreen()
    logger.dbg(string.format("requesting fullscreen: %s", not is_fullscreen))
    local dummy, api = canToggleFullscreen()
    if api >= 19 then
        self:_toggleFullscreenImmersive()
    elseif api >= 16 then
        self:_toggleFullscreenLegacy()
    else
        self:_toggleStatusBarVisibility()
    end
end

function Device:info()
    local is_eink, eink_platform = android.isEink()
    local product_type = android.getPlatformName()

    local common_text = T(_("%1\n\nOS: Android %2, api %3 on %4\nBuild flavor: %5\n"),
        android.prop.product, getCodename(), Device.firmware_rev, jit.arch, android.prop.flavor)

    local platform_text = ""
    if product_type ~= "android" then
        platform_text = "\n" .. T(_("Device type: %1"), product_type) .. "\n"
    end

    local eink_text = ""
    if is_eink then
        eink_text = "\n" .. T(_("E-ink display supported.\nPlatform: %1"), eink_platform) .. "\n"
    end

    local wakelocks_text = ""
    if android.needsWakelocks() then
        wakelocks_text = "\n" .. _("This device needs CPU, screen and touchscreen always on.\nScreen timeout will be ignored while the app is in the foreground!") .. "\n"
    end

    return common_text..platform_text..eink_text..wakelocks_text
end

function Device:isDeprecated()
    return self.firmware_rev < 18
end

function Device:test()
    android.runTest()
end

function Device:exit()
    Generic.exit(self)

    android.LOGI(string.format("Stopping %s main activity", android.prop.name))
    android.lib.ANativeActivity_finish(android.app.activity)
end

function Device:canExecuteScript(file)
    local file_ext = string.lower(util.getFileNameSuffix(file))
    if android.prop.flavor ~= "fdroid" and file_ext == "sh" then
        return true
    end
end

function Device:isValidPath(path)
    -- scoped storage: virtual /saf paths are valid only inside writable library folders
    if path and (path == "/saf" or path:sub(1, 5) == "/saf/") then
        return self:isSafWritable(path)
    end
    -- the fast check
    if android.isPathInsideSandbox(path) then
        return true
    end

    -- the thorough check
    local real_ext_storage = FFIUtil.realpath(android.getExternalStoragePath())
    local real_path = FFIUtil.realpath(path)

    if real_path then
        return real_path:sub(1, #real_ext_storage) == real_ext_storage
    else
        return false
    end
end

--- Scoped storage: load the native shim (koreader-base safshim.c) and bridge Lua to it.
-- Paths under /saf/ are served by the shim inside libkoreader-monolibtic:
--   /saf/.fd/<fd>/<name>  single documents opened with the system picker,
--   /saf/<Folder>/...     library folders (persisted tree grants, listed via JNI).
-- Lua's own io/os libraries (libluajit) and realpath() aren't wrapped, so patch those here.
function Device:_initSafShim()
    if self._saf_shim ~= nil then return self._saf_shim end
    self._saf_shim = false
    if not (android.isScopedStorage and android.isScopedStorage()) then return false end
    ffi.cdef[[
const char *ko_saf_register(int fd, const char *name);
int ko_saf_init(void *vm, void *activity);
int ko_saf_open(const char *path);
int ko_saf_open_flags(const char *path, int flags);
int ko_saf_remove(const char *path, int mode);
int ko_saf_rename(const char *from, const char *to);
int ko_saf_mkdir(const char *path);
]]
    local ok, lib = pcall(ffi.load, android.nativeLibraryDir .. "/libkoreader-monolibtic.so")
    if not ok then
        logger.err("SAF shim: cannot load monolibtic:", lib)
        return false
    end
    if lib.ko_saf_init(android.app.activity.vm, android.app.activity.clazz) ~= 0 then
        logger.warn("SAF shim: library folders unavailable (init failed)")
    end
    self._saf_shim = lib

    local function is_saf(path)
        return type(path) == "string" and (path == "/saf" or path:sub(1, 5) == "/saf/")
    end
    -- realpath(): libc doesn't know /saf; keep such paths as they are (normalized).
    local orig_realpath = FFIUtil.realpath
    FFIUtil.realpath = function(path)
        if is_saf(path) then
            if lfs.attributes(path, "mode") == nil then return nil end
            path = path:gsub("/+", "/"):gsub("(.)/$", "%1")
            return path
        end
        return orig_realpath(path)
    end
    local function errstr(path)
        local err = ffi.errno()
        return path .. ": " .. ffi.string(C.strerror(err)), err
    end
    -- io.open(): access to /saf paths through the shim. A provider fd can't be turned into a Lua
    -- file (reopening /proc/self/fd/N is denied by FUSE), so return a small file-like object over
    -- the fd supporting what KOReader uses: read(n|"*a"|"*l"), write, seek, lines, flush, close.
    -- Library folders are writable when their grant is; single picked documents are read-only.
    local SafFile = {}
    SafFile.__index = SafFile
    local buf = ffi.new("uint8_t[?]", 65536)
    function SafFile:_readn(n)
        local parts, got = {}, 0
        while got < n do
            local r = tonumber(C.read(self.fd, buf, math.min(65536, n - got)))
            if r <= 0 then break end
            parts[#parts + 1] = ffi.string(buf, r)
            got = got + r
        end
        if got == 0 and n > 0 then return nil end
        return table.concat(parts)
    end
    function SafFile:read(fmt)
        if self.fd < 0 then return nil, "closed file" end
        fmt = fmt or "*l"
        if type(fmt) == "number" then return self:_readn(fmt) end
        if fmt:sub(1, 1) == "*" then fmt = fmt:sub(2) end
        if fmt:sub(1, 1) == "a" then return self:_readn(math.huge) or "" end
        if fmt:sub(1, 1) == "l" or fmt:sub(1, 1) == "L" then
            local line = {}
            while true do
                local c = self:_readn(1)
                if c == nil then break end
                if c == "\n" then
                    if fmt:sub(1, 1) == "L" then line[#line + 1] = c end
                    return table.concat(line)
                end
                line[#line + 1] = c
            end
            return #line > 0 and table.concat(line) or nil
        end
        return nil, "unsupported read format"
    end
    function SafFile:lines() return function() return self:read("*l") end end
    function SafFile:seek(whence, offset)
        local w = ({ set = 0, cur = 1, ["end"] = 2 })[whence or "cur"] or 1
        local pos = tonumber(C.lseek(self.fd, offset or 0, w))
        if pos < 0 then return nil, "seek failed" end
        return pos
    end
    function SafFile:close()
        if self.fd >= 0 then C.close(self.fd); self.fd = -1 end
        return true
    end
    function SafFile:write(...)
        if self.fd < 0 then return nil, "closed file" end
        if not self.writable then return nil, "Bad file descriptor", 9 end
        for i = 1, select("#", ...) do
            local data = tostring((select(i, ...)))
            local off, len = 0, #data
            while off < len do
                local w = tonumber(C.write(self.fd, ffi.cast("const char *", data) + off, len - off))
                if w <= 0 then
                    local err = ffi.errno()
                    return nil, ffi.string(C.strerror(err)), err
                end
                off = off + w
            end
        end
        return self
    end
    function SafFile:flush() return self end
    function SafFile:setvbuf() return true end
    -- for ffiutil.fsyncOpenedFile(): C.fileno() needs a FILE*, so expose the raw fd instead
    function SafFile:getfd() return self.fd end

    local O_RDONLY, O_WRONLY, O_RDWR = 0, 1, 2
    local O_CREAT, O_TRUNC, O_APPEND = 64, 512, 1024 -- bionic/Linux values
    local function mode_flags(mode)
        local plus = mode:find("+", 1, true) ~= nil
        local m = mode:sub(1, 1)
        if m == "r" then return plus and O_RDWR or O_RDONLY, plus end
        if m == "w" then return bit.bor(plus and O_RDWR or O_WRONLY, O_CREAT, O_TRUNC), true end
        if m == "a" then return bit.bor(plus and O_RDWR or O_WRONLY, O_CREAT, O_APPEND), true end
    end

    local orig_io_open = io.open
    io.open = function(path, mode) -- luacheck: ignore 122
        if is_saf(path) then
            mode = mode or "r"
            local flags, writable = mode_flags(mode)
            if not flags then return nil, path .. ": Invalid argument", 22 end
            local fd = lib.ko_saf_open_flags(path, flags)
            if fd < 0 then return nil, errstr(path) end
            return setmetatable({ fd = fd, writable = writable }, SafFile)
        end
        return orig_io_open(path, mode)
    end

    -- os.remove/os.rename live in libluajit (not wrapped): route /saf paths to the shim.
    local orig_os_remove = os.remove
    os.remove = function(path) -- luacheck: ignore 122
        if is_saf(path) then
            if lib.ko_saf_remove(path, 2) ~= 0 then return nil, errstr(path) end
            return true
        end
        return orig_os_remove(path)
    end
    local orig_os_rename = os.rename
    os.rename = function(from, to) -- luacheck: ignore 122
        if is_saf(from) or is_saf(to) then
            if lib.ko_saf_rename(from, to) ~= 0 then return nil, errstr(from) end
            return true
        end
        return orig_os_rename(from, to)
    end
    -- dofile/loadfile read through libluajit's own fopen: load /saf files via our io.open.
    -- Honour loadfile's mode/env arguments (DocSettings loads sidecars as text into an empty env).
    local function saf_loadfile(path, mode, env)
        local f, err = io.open(path, "rb")
        if not f then return nil, err end
        local data = f:read("*a")
        f:close()
        local is_binary = data:byte(1) == 27
        if mode and not mode:find(is_binary and "b" or "t", 1, true) then
            return nil, string.format("attempt to load a %s chunk (mode is '%s')",
                is_binary and "binary" or "text", mode)
        end
        local fn, lerr = loadstring(data, "@" .. path)
        if fn and env ~= nil then setfenv(fn, env) end
        return fn, lerr
    end
    local orig_loadfile = loadfile
    loadfile = function(path, ...) -- luacheck: ignore 121
        if is_saf(path) then return saf_loadfile(path, ...) end
        return orig_loadfile(path, ...)
    end
    local orig_dofile = dofile
    dofile = function(path) -- luacheck: ignore 121
        if is_saf(path) then
            local fn, err = saf_loadfile(path)
            if not fn then error(err, 2) end
            return fn()
        end
        return orig_dofile(path)
    end
    -- fsync helpers call C.fileno(luafile) / open(dir): make them no-ops for /saf
    -- (providers persist on close).
    local orig_fsync_file = FFIUtil.fsyncOpenedFile
    FFIUtil.fsyncOpenedFile = function(f, ...)
        if type(f) == "table" and getmetatable(f) == SafFile then
            if f.fd >= 0 then C.fsync(f.fd) end
            return true
        end
        return orig_fsync_file(f, ...)
    end
    local orig_fsync_dir = FFIUtil.fsyncDirectory
    FFIUtil.fsyncDirectory = function(path, ...)
        if is_saf(path) then return true end
        return orig_fsync_dir(path, ...)
    end
    logger.info("SAF shim: ready")
    return lib
end

--- Scoped storage: can we write inside this /saf path (library folder with a write grant)?
function Device:isSafWritable(path)
    if not self._saf_shim or type(path) ~= "string" then return false end
    if path:sub(1, 5) ~= "/saf/" or path:sub(1, 9) == "/saf/.fd/" then return false end
    -- walk up to an existing ancestor (the file may not exist yet)
    local p = path:gsub("/+$", "")
    while p ~= "/saf" and p ~= "" do
        local attr = lfs.attributes(p)
        if attr then
            return attr.permissions and attr.permissions:sub(2, 2) == "w" or false
        end
        p = p:match("^(.*)/[^/]*$") or ""
    end
    return false
end

--- Scoped storage: hand a SAF file descriptor to the native shim, which serves
-- open/fopen/stat of the returned "/saf/.fd/<fd>/<name>" path from that fd.
function Device:registerSafDocument(fd, name)
    local lib = self:_initSafShim()
    if not lib then return end
    local p = lib.ko_saf_register(fd, name or "document")
    if p == nil then
        logger.err("SAF shim: register failed for fd", fd)
        return
    end
    local path = ffi.string(p)
    logger.info("SAF shim: fd", fd, "->", path)
    return path
end

function Device:canOpenSafDocuments()
    return android.isScopedStorage and android.isScopedStorage()
end

function Device:openSafDocument()
    android.safOpenDocument()
end

function Device:getLibraryFolders()
    return android.getLibraryFolders()
end

--- Scoped storage: open library-folder files in this (main) process so that a forked
-- subprocess, which can't call into the JVM, can read them through inherited descriptors.
function Device:safPreopen(paths)
    local lib = self._saf_shim
    if not lib then return end
    if not self._saf_preopen_cdef then
        ffi.cdef[[
int ko_saf_preopen(const char *path);
void ko_saf_preopen_clear(void);
]]
        self._saf_preopen_cdef = true
    end
    local n = 0
    for _, path in ipairs(paths) do
        if type(path) == "string" and path:sub(1, 5) == "/saf/" and path:sub(1, 9) ~= "/saf/.fd/" then
            if lib.ko_saf_preopen(path) >= 0 then n = n + 1 end
        end
    end
    logger.dbg("SAF shim: pre-opened", n, "files for subprocess")
end

function Device:safPreopenClear()
    if self._saf_shim and self._saf_preopen_cdef then
        self._saf_shim.ko_saf_preopen_clear()
    end
end

function Device:addLibraryFolder()
    android.addLibraryFolder()
end

function Device:removeLibraryFolder(name)
    return android.removeLibraryFolder(name)
end

function Device:showLightDialog()
    -- Delay it until next tick so that the event loop gets a chance to drain the input queue,
    -- and consume the APP_CMD_LOST_FOCUS event.
    -- This helps prevent ANRs on Tolino (c.f., #6583 & #7552).
    UIManager:nextTick(function() self:_showLightDialog() end)
end

function Device:_showLightDialog()
    local title = android.isEink() and _("Frontlight settings") or _("Light settings")
    android.lights.showDialog(title, _("Brightness"), _("Warmth"), _("OK"), _("Cancel"))

    local action = android.lights.dialogState()
    while action == C.ALIGHTS_DIALOG_OPENED do
        FFIUtil.usleep(250) -- dont pin the CPU
        action = android.lights.dialogState()
    end
    -- The launcher restores its preview on Cancel without changing PowerD.
    if action == C.ALIGHTS_DIALOG_OK then
        self.powerd.fl_intensity = self.powerd:frontlightIntensityHW()
        self.powerd:_decideFrontlightState()
        logger.dbg("Dialog OK, brightness: " .. self.powerd.fl_intensity)
        if android.isWarmthDevice() then
            self.powerd.fl_warmth = self.powerd:frontlightWarmthHW()
            logger.dbg("Dialog OK, warmth: " .. self.powerd.fl_warmth)
        end
        UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    end
end

function Device:download(link, name, ok_text)
    local ConfirmBox = require("ui/widget/confirmbox")
    local InfoMessage = require("ui/widget/infomessage")
    local ok = android.download(link, name)
    if ok == C.ADOWNLOAD_EXISTS then
        self:install()
    elseif ok == C.ADOWNLOAD_OK then
        android.ota.isRunning = true
        UIManager:show(InfoMessage:new{
            text = ok_text,
            timeout = 3,
        })
    elseif ok == C.ADOWNLOAD_FAILED then
        UIManager:show(ConfirmBox:new{
            text = _("Your device seems to be unable to download packages.\nRetry using the browser?"),
            ok_text = _("Retry"),
            ok_callback = function() self:openLink(link) end,
        })
    end
end

function Device:install()
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Update is ready. Install it now?"),
        ok_text = _("Install"),
        ok_callback = function()
            UIManager:broadcastEvent(Event:new("FlushSettings"))
            UIManager:tickAfterNext(function()
                android.ota.install()
                android.ota.isPending = false
            end)
        end,
    })
end

-- todo: Wouldn't we like an android.deviceIdentifier() method, so we can use better default paths?
function Device:getDefaultCoverPath()
    if android.prop.product == "ntx_6sl" then -- Tolino HD4 and other
        return android.getExternalStoragePath() .. "/suspend_others.jpg"
    else
        return android.getExternalStoragePath() .. "/cover.jpg"
    end
end

android.LOGI(string.format("Android %s - %s (API %d) - flavor: %s",
    android.prop.version, getCodename(), Device.firmware_rev, android.prop.flavor))

return Device