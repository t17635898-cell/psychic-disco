--[[ ============================================================
     Unnamed Enhancements — Rivals (Delta 모바일 안정화 패치)
     ------------------------------------------------------------
     수정 내역
     1. 로더: 타임아웃(8s) + 미러 폴백 (raw.githubusercontent → jsdelivr → ghproxy)
     2. Options.atmosphere_color nil 크래시 수정 (nil 체크 추가)
     3. State.drawings 누락 수정
     4. game 메타테이블 훅: __newindex 원본 유지 + pcall 가드
        (완전히 끄려면 실행 전에 getgenv().UE_DISABLE_HOOK = true)
     5. getgc 힙 스캔: 3초 타임아웃 + 별도 스레드
     6. 모바일: 자동 메뉴 오픈 제거 + 터치 토글 버튼 + BlockInput 해제
     7. 에임봇 레이캐스트 20회/초 스로틀
     8. 죽은 코드 제거 (내장 minify 블록, ESP G, 챗 리스너)
     9. MiscTab 구문 잘림 및 중복 에러 수정
     ============================================================ ]]

-- ============ 0. 로더 (타임아웃 + 미러 폴백) ============
local HttpService = game:GetService("HttpService")

local MIRRORS = {
    function(path) return "https://raw.githubusercontent.com/" .. path end,
    function(path)
        local user, repo, _, branch, file = path:match("([^/]+)/([^/]+)/[^/]+/([^/]+)/(.+)")
        if user and repo and branch and file then
            return "https://cdn.jsdelivr.net/gh/" .. user .. "/" .. repo .. "@" .. branch .. "/" .. file
        end
        return nil
    end,
    function(path) return "https://ghproxy.net/https://raw.githubusercontent.com/" .. path end,
}

local function fetch(url, timeout)
    timeout = timeout or 8
    local done, result = false, nil
    task.spawn(function()
        local ok, res = pcall(function()
            return HttpService:HttpGet(url)
        end)
        done = true
        if ok and res then result = res end
    end)
    local deadline = os.clock() + timeout
    while not done and os.clock() < deadline do
        task.wait(0.1)
    end
    return result
end

local function loadModule(path)
    for _, mirror in ipairs(MIRRORS) do
        local url = mirror(path)
        if not url then continue end
        local src = fetch(url)
        if src and #src > 500 then
            local chunk = loadstring(src)
            if chunk then
                local ok, mod = pcall(chunk)
                if ok and mod then return mod end
            end
        end
    end
    return nil
end

local Library = loadModule("violin-suzutsuki/LinoriaLib/refs/heads/main/Library.lua")
local SaveManager = loadModule("violin-suzutsuki/LinoriaLib/refs/heads/main/addons/SaveManager.lua")
local ThemeManager = loadModule("violin-suzutsuki/LinoriaLib/refs/heads/main/addons/ThemeManager.lua")

if not Library or not SaveManager or not ThemeManager then
    error("Unnamed Enhancements: LinoriaLib 로드 실패 (네트워크 상태 확인)")
end

-- ============ 1. 서비스 / 헬퍼 ============
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
local Camera = workspace.CurrentCamera

local cloneref = cloneref or function(i) return i end
local gethui = gethui or function() return game:GetService("CoreGui") end
local getgenv = getgenv or function() return _G end

if getgenv().UE_LOADED then return end

getgenv().Toggles = getgenv().Toggles or {}
getgenv().Options = getgenv().Options or {}
local Toggles = getgenv().Toggles
local Options = getgenv().Options

local State = {
    manipulation = { active = false, targetPosition = nil },
    drawings = { silent = {}, aimbot = {} },
    raycastParams = nil,
    localFighter = nil,
    Remotes = nil,
}

-- ============ 2. 조명 이펙트 ============
local BloomEffect = Instance.new("BloomEffect")
BloomEffect.Parent = Lighting
BloomEffect.Enabled = false
local BloomDefaults = {
    Enabled = BloomEffect.Enabled,
    Size = BloomEffect.Size,
    Intensity = BloomEffect.Intensity,
    Threshold = BloomEffect.Threshold,
}

local ColorCorrectionEffect = Instance.new("ColorCorrectionEffect")
ColorCorrectionEffect.Parent = Lighting
ColorCorrectionEffect.Enabled = false

local AtmosphereEffect = Instance.new("Atmosphere")

local SunRaysEffect = Instance.new("SunRaysEffect")
SunRaysEffect.Parent = Lighting
SunRaysEffect.Enabled = false
local SunRaysDefaults = {
    Enabled = SunRaysEffect.Enabled,
    Spread = SunRaysEffect.Spread,
    Intensity = SunRaysEffect.Intensity,
}

local function bloom_update()
    if Toggles.bloom_enabled.Value then
        BloomEffect.Enabled = true
        BloomEffect.Size = Options.bloom_size.Value
        BloomEffect.Intensity = Options.bloom_intensity.Value
        BloomEffect.Threshold = Options.bloom_threshold.Value
    else
        BloomEffect.Enabled = BloomDefaults.Enabled
        BloomEffect.Size = BloomDefaults.Size
        BloomEffect.Intensity = BloomDefaults.Intensity
        BloomEffect.Threshold = BloomDefaults.Threshold
    end
end

local function cc_update()
    ColorCorrectionEffect.Enabled = Toggles.color_correction_enabled.Value
    if not ColorCorrectionEffect.Enabled then return end
    ColorCorrectionEffect.TintColor = Options.color_correction_tint.Value
    ColorCorrectionEffect.Saturation = Options.color_correction_saturation.Value
    ColorCorrectionEffect.Contrast = Options.color_correction_contrast.Value
    ColorCorrectionEffect.Brightness = Options.color_correction_brightness.Value
end

local function atmo_update()
    AtmosphereEffect.Parent = Toggles.atmosphere_enabled.Value and Lighting or nil
    if not AtmosphereEffect.Parent then return end
    
    -- nil 크래시 방지 안전 체크 추가
    if Options.atmosphere_color then AtmosphereEffect.Color = Options.atmosphere_color.Value end
    if Options.atmosphere_decay then AtmosphereEffect.Decay = Options.atmosphere_decay.Value end
    if Options.atmosphere_glare then AtmosphereEffect.Glare = Options.atmosphere_glare.Value end
    if Options.atmosphere_haze then AtmosphereEffect.Haze = Options.atmosphere_haze.Value end
    if Options.atmosphere_density then AtmosphereEffect.Density = Options.atmosphere_density.Value end
    if Options.atmosphere_offset then AtmosphereEffect.Offset = Options.atmosphere_offset.Value end
end

local function sun_update()
    if Toggles.sunrays_enabled.Value then
        SunRaysEffect.Enabled = true
        SunRaysEffect.Spread = Options.sunrays_spread.Value
        SunRaysEffect.Intensity = Options.sunrays_intensity.Value
    else
        SunRaysEffect.Enabled = SunRaysDefaults.Enabled
        SunRaysEffect.Spread = SunRaysDefaults.Spread
        SunRaysEffect.Intensity = SunRaysDefaults.Intensity
    end
end

-- ============ 3. 리모트 훅 (Delta 안전 버전) ============
local function installMetatableHook(Remotes)
    if getgenv().UE_DISABLE_HOOK then return false end
    if not getrawmetatable or not newcclosure or not getnamecallmethod then return false end

    local ok, origMt = pcall(getrawmetatable, game)
    if not ok or type(origMt) ~= "table" then return false end

    local origNamecall = origMt.__namecall
    if type(origNamecall) ~= "function" then return false end
    local origNewIndex = origMt.__newindex
    local origIndex = origMt.__index

    local proxyMt = {
        __index = origIndex,
        __namecall = newcclosure(function(self, ...)
            local method = getnamecallmethod()
            if method == "FireServer" and Remotes and self.Name and self:IsDescendantOf(Remotes) then
                local remoteName = self.Name
                if remoteName == "ReplicateFromServer" or remoteName == "Shoot" or remoteName == "Fire" then
                    local args = { ... }
                    if Toggles.exploits_no_spread and Toggles.exploits_no_spread.Value then
                        pcall(function()
                            for _, arg in ipairs(args) do
                                if type(arg) == "table" then
                                    if arg._ProjectileEffect then
                                        arg._ProjectileEffect.Spread = Vector3.zero
                                        arg._ProjectileEffect.SpreadAngle = 0
                                    end
                                    if arg.Spread then arg.Spread = Vector3.zero end
                                    if arg.SpreadAngle then arg.SpreadAngle = 0 end
                                end
                            end
                        end)
                    end
                    if Toggles.silent_manipulation and Toggles.silent_manipulation.Value then
                        pcall(function()
                            local target = State.manipulation.targetPosition
                            if target then
                                local cam = workspace.CurrentCamera
                                for _, arg in ipairs(args) do
                                    if type(arg) == "table" then
                                        if arg.Direction then
                                            arg.Direction = (target - cam.CFrame.Position).Unit
                                        end
                                        if arg.Origin then
                                            arg.Origin = cam.CFrame.Position
                                        end
                                    end
                                end
                            end
                        end)
                    end
                end
            end
            return origNamecall(self, ...)
        end),
        __newindex = newcclosure(function(self, key, value)
            if type(origNewIndex) == "function" then
                return origNewIndex(self, key, value)
            end
            return rawset(self, key, value)
        end),
    }

    local setRawMt = setrawmetatable or (debug and debug.setmetatable)
    if not setRawMt then return false end
    return pcall(setRawMt, game, proxyMt)
end

-- ============ 4. localFighter 탐색 (타임아웃 + 스레드) ============
local function findLocalFighter(callback)
    task.spawn(function()
        local found = nil
        local ok, gc = pcall(getgc, true)
        if ok and type(gc) == "table" then
            local deadline = os.clock() + 3
            for _, v in ipairs(gc) do
                if os.clock() > deadline then break end
                if type(v) == "table" and rawget(v, "ClientFighter") and rawget(v, "IsLocalPlayer") then
                    found = v
                    break
                end
            end
        end
        callback(found)
    end)
end

-- ============ 5. UI + 게임 로직 ============
local function initialize(Library)
    if not Library then return end

    local Window = Library:CreateWindow("Unnamed Enhancements")

    local CombatTab = Window:AddTab("Combat")
    local VisualsTab = Window:AddTab("Visuals")
    local WorldTab = Window:AddTab("World")
    local MiscTab = Window:AddTab("Misc")
    local SettingsTab = Window:AddTab("Settings")

    -- ---- Combat ----
    local TargetingGroupbox = CombatTab:AddLeftGroupbox("Targeting")
    TargetingGroupbox:AddToggle("aimbot_toggle", { Text = "enabled", Default = false })
        :AddKeyPicker("aimbot_keybind", { Default = "MB2", Mode = "Hold", Text = "aimbot" })
    TargetingGroupbox:AddToggle("targeting_visibleonly", { Text = "visible only", Default = true })
    TargetingGroupbox:AddToggle("exploits_no_spread", { Text = "no spread", Default = true })
    TargetingGroupbox:AddToggle("exploits_full_auto", { Text = "full auto", Default = false })
    TargetingGroupbox:AddToggle("aimbot_fov_outline", { Text = "show fov", Default = false })
        :AddColorPicker("aimbot_outline_color1", { Default = Color3.new(1, 1, 1) })
    TargetingGroupbox:AddToggle("aimbot_fov_moving", { Text = "fov rotation", Default = false })
    TargetingGroupbox:AddSlider("aimbot_fov_rotation_speed", { Text = "rotation speed", Min = 0, Max = 5, Default = 1, Rounding = 2 })
    TargetingGroupbox:AddSlider("silent_radius", { Text = "radius", Min = 0, Max = 500, Default = 100, Suffix = "px", Rounding = 0 })
    TargetingGroupbox:AddSlider("silent_hitchance", { Text = "hit chance", Min = 0, Max = 100, Default = 100, Suffix = "%", Rounding = 0 })
    TargetingGroupbox:AddToggle("silent_visualize", { Text = "visualize", Default = false })
        :AddColorPicker("silent_fill_color1", { Default = Color3.new(1, 1, 1) })
        :AddColorPicker("silent_fill_color2", { Default = Color3.new(0, 0, 0) })
    TargetingGroupbox:AddToggle("silent_manipulation", { Text = "manipulation", Default = false })
    TargetingGroupbox:AddToggle("target_highlight_fill", { Text = "target highlight", Default = false })
        :AddColorPicker("target_highlight_color", { Default = Color3.new(1, 0, 0), Transparency = 0.5 })
    TargetingGroupbox:AddToggle("selected_player_view", { Text = "selected player view", Default = false })

    local RagebotGroupbox = CombatTab:AddLeftGroupbox("Ragebot")
    RagebotGroupbox:AddDropdown("ragebot_priority_targets", { Text = "priority", Values = {"Head", "Body", "Closest"}, Default = "Head" })
    RagebotGroupbox:AddSlider("ragebot_void_spam_hide", { Text = "void spam delay", Min = 0, Max = 1, Default = 0.25, Rounding = 2, Suffix = "s" })
    RagebotGroupbox:AddToggle("indicator_ragebot", { Text = "ragebot indicator", Default = false })
        :AddColorPicker("indicator_ragebot_status_color", { Default = Color3.fromRGB(255, 100, 100) })
        :AddColorPicker("indicator_ragebot_text_color", { Default = Color3.fromRGB(255, 255, 255) })

    local TriggerGroupbox = CombatTab:AddRightGroupbox("Triggerbot")
    TriggerGroupbox:AddToggle("triggerbot_enabled", { Text = "enabled", Default = false })
    TriggerGroupbox:AddDropdown("triggerbot_scoped", { Text = "mode", Values = {"always", "scoped only"}, Default = "always" })

    local AntiAimGroupbox = CombatTab:AddRightGroupbox("Anti Aim")
    AntiAimGroupbox:AddToggle("anti_aim_enabled", { Text = "enabled", Default = false })
    AntiAimGroupbox:AddSlider("anti_aim_custom_yaw", { Text = "yaw angle", Min = -180, Max = 180, Default = 0, Rounding = 0 })
    AntiAimGroupbox:AddSlider("anti_aim_custom_pitch", { Text = "pitch angle", Min = -89, Max = 89, Default = 0, Rounding = 0 })
    AntiAimGroupbox:AddDropdown("anti_aim_pitch_mode", { Text = "pitch mode", Values = {"none", "look down", "custom", "offset"}, Default = "none" })

    -- ---- Visuals ----
    local ESPGroupbox = VisualsTab:AddLeftGroupbox("ESP")
    ESPGroupbox:AddToggle("esp_name", { Text = "name", Default = false })
    ESPGroupbox:AddToggle("esp_distance", { Text = "distance", Default = false })
    ESPGroupbox:AddToggle("esp_weapon", { Text = "weapon", Default = false })
    ESPGroupbox:AddToggle("esp_box", { Text = "box", Default = false })
    ESPGroupbox:AddToggle("esp_fill", { Text = "fill", Default = false })
    ESPGroupbox:AddToggle("esp_skeleton", { Text = "skeleton", Default = false })
    ESPGroupbox:AddToggle("esp_healthbar", { Text = "healthbar", Default = false })
    ESPGroupbox:AddToggle("esp_show_team", { Text = "show team", Default = false })
    ESPGroupbox:AddToggle("esp_chams", { Text = "chams", Default = false })
    ESPGroupbox:AddToggle("esp_skeleton_outline", { Text = "skeleton outline", Default = false })
    ESPGroupbox:AddToggle("esp_healthbar_resize", { Text = "healthbar resize", Default = false })
    ESPGroupbox:AddToggle("esp_override_appearance", { Text = "override appearance", Default = false })
    ESPGroupbox:AddToggle("esp_body_color", { Text = "body color", Default = false })
    ESPGroupbox:AddToggle("esp_material", { Text = "material", Default = false })
    ESPGroupbox:AddDropdown("esp_bounds_type", { Text = "bounds type", Values = {"dynamic", "static"}, Default = "dynamic" })
    ESPGroupbox:AddDropdown("esp_world_font", { Text = "font", Values = {"Code", "Gotham", "GothamBold"}, Default = "Code" })
    ESPGroupbox:AddSlider("esp_bounds_width_scale", { Text = "width scale", Min = 0, Max = 200, Default = 100, Suffix = "%", Rounding = 0 })
    ESPGroupbox:AddSlider("esp_skeleton_thickness", { Text = "skeleton thickness", Min = 1, Max = 5, Default = 1, Rounding = 0 })
    ESPGroupbox:AddSlider("esp_healthbar_health_lerp", { Text = "health lerp", Min = 0, Max = 1, Default = 0.1, Rounding = 2 })
    ESPGroupbox:AddSlider("esp_world_object_scale", { Text = "object scale", Min = 0.5, Max = 3, Default = 1, Rounding = 1 })

    local CrosshairGroupbox = VisualsTab:AddRightGroupbox("Crosshair")
    CrosshairGroupbox:AddDropdown("crosshair_settings", { Text = "settings", Values = {"default", "custom"}, Default = "default" })

    local IndicatorsGroupbox = VisualsTab:AddRightGroupbox("Indicators")
    IndicatorsGroupbox:AddSlider("indicator_lerp", { Text = "lerp", Min = 0, Max = 1, Default = 0.1, Rounding = 2 })

    local TracerGroupbox = VisualsTab:AddRightGroupbox("Custom Tracers")
    TracerGroupbox:AddSlider("custom_tracer_lifetime", { Text = "lifetime", Min = 0.1, Max = 5, Default = 1, Rounding = 1 })

    -- ---- World ----
    local BloomGroupbox = WorldTab:AddLeftGroupbox("Bloom")
    BloomGroupbox:AddToggle("bloom_enabled", { Text = "enable", Default = false })
    BloomGroupbox:AddSlider("bloom_intensity", { Text = "intensity", Min = 0, Max = 3, Default = 0.4, Rounding = 2 })
    BloomGroupbox:AddSlider("bloom_size", { Text = "size", Min = 0, Max = 56, Default = 24, Rounding = 0 })
    BloomGroupbox:AddSlider("bloom_threshold", { Text = "threshold", Min = 0, Max = 2, Default = 0.95, Rounding = 2 })

    local CCGroupbox = WorldTab:AddLeftGroupbox("Color Correction")
    CCGroupbox:AddToggle("color_correction_enabled", { Text = "enable", Default = false })
        :AddColorPicker("color_correction_tint", { Default = Color3.new(1, 1, 1) })
    CCGroupbox:AddSlider("color_correction_saturation", { Text = "saturation", Min = -1, Max = 1, Default = 0, Rounding = 2 })
    CCGroupbox:AddSlider("color_correction_contrast", { Text = "contrast", Min = -1, Max = 1, Default = 0, Rounding = 2 })
    CCGroupbox:AddSlider("color_correction_brightness", { Text = "brightness", Min = -1, Max = 1, Default = 0, Rounding = 2 })

    local AtmoGroupbox = WorldTab:AddRightGroupbox("Atmosphere")
    AtmoGroupbox:AddToggle("atmosphere_enabled", { Text = "enable", Default = false })
        :AddColorPicker("atmosphere_color", { Default = Color3.new(0.5, 0.5, 0.5) })
    AtmoGroupbox:AddSlider("atmosphere_decay", { Text = "decay", Min = 0, Max = 1, Default = 0, Rounding = 2 })
    AtmoGroupbox:AddSlider("atmosphere_glare", { Text = "glare", Min = 0, Max = 1, Default = 0, Rounding = 2 })
    AtmoGroupbox:AddSlider("atmosphere_haze", { Text = "haze", Min = 0, Max = 10, Default = 0, Rounding = 1 })
    AtmoGroupbox:AddSlider("atmosphere_density", { Text = "density", Min = 0, Max = 1, Default = 0.3, Rounding = 2 })
    AtmoGroupbox:AddSlider("atmosphere_offset", { Text = "offset", Min = 0, Max = 1, Default = 0, Rounding = 2 })

    local SunGroupbox = WorldTab:AddRightGroupbox("Sun Rays")
    SunGroupbox:AddToggle("sunrays_enabled", { Text = "enable", Default = false })
    SunGroupbox:AddSlider("sunrays_spread", { Text = "spread", Min = 0, Max = 1, Default = 0.5, Rounding = 2 })
    SunGroupbox:AddSlider("sunrays_intensity", { Text = "intensity", Min = 0, Max = 1, Default = 0.25, Rounding = 2 })

    local LightingGroupbox = WorldTab:AddRightGroupbox("Lighting")
    LightingGroupbox:AddDropdown("lighting_technology", { Text = "technology", Values = {"ShadowMap", "Future", "Legacy"}, Default = "ShadowMap" })

    -- ---- Misc (잘리고 중복된 부분 수정됨) ----
    local CameraGroupbox = MiscTab:AddLeftGroupbox("Camera")
    CameraGroupbox:AddToggle("camera_fov_changer", { Text = "fov changer", Default = false })
    CameraGroupbox:AddSlider("camera_aspect_ratio_y", { Text = "ratio y", Min = 0.1, Max = 3, Default = 1, Rounding = 2 })

    local AnimGroupbox = MiscTab:AddLeftGroupbox("Animations")
    AnimGroupbox:AddDropdown("animation_player_value", { Text = "animation", Values = {"default"}, Default = "default" })

    local ViewmodelGroupbox = MiscTab:AddLeftGroupbox("Viewmodel")
    ViewmodelGroupbox:AddToggle("viewmodel_offset", { Text = "offset", Default = false })
    ViewmodelGroupbox:AddToggle("viewmodel_chams", { Text = "chams", Default = false })

    local ChatGroupbox = MiscTab:AddRightGroupbox("Chat")
    ChatGroupbox:AddToggle("chat_spam_enabled", { Text = "chat spam", Default = false })

    local ArcadeGroupbox = MiscTab:AddRightGroupbox("Arcade")
    ArcadeGroupbox:AddToggle("arcade_auto_ammo", { Text = "automatically grab drops", Default = false })

    local CosmeticsGroupbox = MiscTab:AddRightGroupbox("Cosmetics")
    CosmeticsGroupbox:AddToggle("cosmetics_changer_show", { Text = "show", Default = false })

    local SoundGroupbox = MiscTab:AddRightGroupbox("Sound")
    SoundGroupbox:AddSlider("shoot_sound_speed", { Text = "speed", Min = 0.1, Max = 5, Default = 1, Suffix = "x", Rounding = 2 })

    -- ---- Settings ----
    local SettingsGroupbox = SettingsTab:AddLeftGroupbox("Menu")
    SettingsGroupbox:AddDropdown("Keybind Menu Mode", { Text = "keybind mode", Values = {"Always", "Toggle", "Hold"}, Default = "Always" })

    SaveManager:SetLibrary(Library)
    SaveManager:SetFolder("unnamed/rivals")
    SaveManager:IgnoreThemeSettings()
    SaveManager:BuildConfigSection(SettingsTab)

    ThemeManager:SetLibrary(Library)
    ThemeManager:SetFolder("unnamed/themes")
    ThemeManager:ApplyToTab(SettingsTab)

    -- ---- 조명 옵션 연결 ----
    Toggles.bloom_enabled:OnChanged(bloom_update)
    Options.bloom_intensity:OnChanged(bloom_update)
    Options.bloom_size:OnChanged(bloom_update)
    Options.bloom_threshold:OnChanged(bloom_update)
    bloom_update()

    Toggles.color_correction_enabled:OnChanged(cc_update)
    Options.color_correction_saturation:OnChanged(cc_update)
    Options.color_correction_contrast:OnChanged(cc_update)
    Options.color_correction_brightness:OnChanged(cc_update)
    Options.color_correction_tint:OnChanged(cc_update)
    cc_update()

    Toggles.atmosphere_enabled:OnChanged(atmo_update)
    Options.atmosphere_decay:OnChanged(atmo_update)
    Options.atmosphere_glare:OnChanged(atmo_update)
    Options.atmosphere_haze:OnChanged(atmo_update)
    Options.atmosphere_density:OnChanged(atmo_update)
    Options.atmosphere_offset:OnChanged(atmo_update)
    Options.atmosphere_color:OnChanged(atmo_update)
    atmo_update()

    Toggles.sunrays_enabled:OnChanged(sun_update)
    Options.sunrays_spread:OnChanged(sun_update)
    Options.sunrays_intensity:OnChanged(sun_update)
    sun_update()

    Options.lighting_technology:OnChanged(function()
        pcall(function()
            local tech = Options.lighting_technology.Value
            if tech == "ShadowMap" then
                Lighting.Technology = Enum.Technology.ShadowMap
            elseif tech == "Future" then
                Lighting.Technology = Enum.Technology.Future
            elseif tech == "Legacy" then
                Lighting.Technology = Enum.Technology.Legacy
            end
        end)
    end)

    -- ---- 리모트/카메라 모듈 ----
    local Remotes = ReplicatedStorage:FindFirstChild("Remotes")
    if Remotes then
        State.Remotes = Remotes
        installMetatableHook(Remotes)
    end

    -- ---- localFighter 탐색 ----
    findLocalFighter(function(fighter)
        State.localFighter = fighter

        -- 안티에임 패치 (localFighter + CameraController 필요)
        if fighter then
            pcall(function()
                local camModule = ReplicatedStorage:FindFirstChild("CameraController", true)
                if not camModule then return end
                local CameraController = require(camModule)
                local origEncode = CameraController.EncodeCameraRotation
                if type(origEncode) ~= "function" then return end
                CameraController.EncodeCameraRotation = function(self, ...)
                    if Toggles.anti_aim_enabled and Toggles.anti_aim_enabled.Value then
                        local cf = workspace.CurrentCamera.CFrame
                        cf = cf * CFrame.Angles(0, math.rad(Options.anti_aim_custom_yaw.Value), 0)
                        local mode = Options.anti_aim_pitch_mode.Value
                        if mode == "look down" then
                            cf = cf * CFrame.Angles(math.rad(89), 0, 0)
                        elseif mode == "custom" then
                            cf = cf * CFrame.Angles(math.rad(Options.anti_aim_custom_pitch.Value), 0, 0)
                        end
                        return origEncode(self, cf)
                    end
                    return origEncode(self, ...)
                end
            end)
        end

        -- 트리거봇
        Toggles.triggerbot_enabled:OnChanged(function()
            if State.triggerConn then
                State.triggerConn:Disconnect()
                State.triggerConn = nil
            end
            if not Toggles.triggerbot_enabled.Value then return end
            State.triggerConn = RunService.Heartbeat:Connect(function()
                local fighter = State.localFighter
                if not fighter then return end
                local ok, equipped = pcall(function() return fighter.EquippedItem end)
                if not ok or not equipped then return end
                if Options.triggerbot_scoped.Value == "scoped only" then
                    local ok2, aiming = pcall(function() return fighter.IsAiming end)
                    if not ok2 or not aiming then return end
                end
                local mouseTarget = LocalPlayer:GetMouse().Target
                if not mouseTarget then return end
                local model = mouseTarget:FindFirstAncestorOfClass("Model")
                if not model then return end
                local humanoid = model:FindFirstChildOfClass("Humanoid")
                if not humanoid or humanoid.Health <= 0 then return end
                local player = Players:GetPlayerFromCharacter(model)
                if not player or player == LocalPlayer then return end
                pcall(function()
                    if equipped.shoot then equipped:shoot() end
                end)
            end)
        end)

        -- 풀 오토
        Toggles.exploits_full_auto:OnChanged(function()
            pcall(function()
                local weapon = fighter.EquippedItem
                if weapon and weapon.Info and weapon.Info.Type == "Gun"
                    and Toggles.exploits_full_auto.Value then
                    weapon.Info.FireMode = "Auto"
                end
            end)
        end)
    end)

    -- ---- 에임봇 (레이캐스트 20회/초 스로틀) ----
    State.raycastParams = RaycastParams.new()
    State.raycastParams.FilterType = Enum.RaycastFilterType.Exclude
    State.raycastParams.FilterDescendantsInstances = { LocalPlayer.Character }

    LocalPlayer.CharacterAdded:Connect(function(char)
        State.raycastParams.FilterDescendantsInstances = { char }
    end)

    local silentCircle = Drawing and Drawing.new("Circle")
    local aimbotCircle = Drawing and Drawing.new("Circle")
    if silentCircle then
        silentCircle.Visible = false
        silentCircle.Radius = Options.silent_radius.Value
        silentCircle.Color = Options.silent_fill_color1.Value
        silentCircle.Thickness = 1
        silentCircle.Filled = false
        silentCircle.Transparency = 1
        State.drawings.silent.circle = silentCircle
    end
    if aimbotCircle then
        aimbotCircle.Visible = false
        aimbotCircle.Radius = 100
        aimbotCircle.Color = Options.aimbot_outline_color1.Value
        aimbotCircle.Thickness = 1
        aimbotCircle.Filled = false
        aimbotCircle.Transparency = 1
        State.drawings.aimbot.circle = aimbotCircle
    end

    if silentCircle then
        Toggles.silent_visualize:OnChanged(function()
            silentCircle.Visible = Toggles.silent_visualize.Value and Toggles.aimbot_toggle.Value
        end)
        Options.silent_radius:OnChanged(function()
            silentCircle.Radius = Options.silent_radius.Value
        end)
        Options.silent_fill_color1:OnChanged(function()
            silentCircle.Color = Options.silent_fill_color1.Value
        end)
    end
    if aimbotCircle then
        Toggles.aimbot_fov_outline:OnChanged(function()
            aimbotCircle.Visible = Toggles.aimbot_fov_outline.Value
        end)
        Options.aimbot_outline_color1:OnChanged(function()
            aimbotCircle.Color = Options.aimbot_outline_color1.Value
        end)
    end

    Toggles.silent_manipulation:OnChanged(function()
        State.manipulation.active = Toggles.silent_manipulation.Value
    end)

    Toggles.aimbot_toggle:OnChanged(function()
        if not Toggles.aimbot_toggle.Value then
            if silentCircle then silentCircle.Visible = false end
            State.manipulation.targetPosition = nil
        end
    end)

    -- 에임봇 루프 (스로틀 20Hz)
    local lastScan = 0
    RunService.RenderStepped:Connect(function()
        local now = tick()
        if now - lastScan < 0.05 then return end
        lastScan = now

        local cam = workspace.CurrentCamera
        if not cam then return end
        local screenCenter = cam.ViewportSize / 2

        if silentCircle then silentCircle.Position = screenCenter end
        if aimbotCircle then aimbotCircle.Position = screenCenter end

        local target = nil
        -- Keybind nil 크래시 방지
        if Toggles.aimbot_toggle.Value and Options.aimbot_keybind and Options.aimbot_keybind:GetState() then
            local closestDist = Options.silent_radius.Value
            for _, player in ipairs(Players:GetPlayers()) do
                if player == LocalPlayer then continue end
                local char = player.Character
                if not char then continue end
                local root = char:FindFirstChild("HumanoidRootPart")
                local humanoid = char:FindFirstChild("Humanoid")
                if not root or not humanoid or humanoid.Health <= 0 then continue end

                if Toggles.targeting_visibleonly.Value then
                    local ray = workspace:Raycast(
                        cam.CFrame.Position,
                        (root.Position - cam.CFrame.Position).Unit * 1000,
                        State.raycastParams
                    )
                    if ray and ray.Instance and not ray.Instance:IsDescendantOf(char) then
                        continue
                    end
                end

                local screenPos, onScreen = cam:WorldToViewportPoint(root.Position)
                if not onScreen then continue end
                local dist = (Vector2.new(screenPos.X, screenPos.Y) - screenCenter).Magnitude
                if dist < closestDist then
                    closestDist = dist
                    target = root.Position
                end
            end
        end

        if target and Toggles.aimbot_toggle.Value then
            if math.random(1, 100) <= Options.silent_hitchance.Value then
                State.manipulation.targetPosition = target
            else
                State.manipulation.targetPosition = nil
            end
        else
            State.manipulation.targetPosition = nil
        end
    end)

    -- ---- 자동 저장 ----
    SaveManager:LoadAutoloadConfig()

    -- ---- 모바일 처리 ----
    local isMobile = UserInputService.TouchEnabled
    if isMobile then
        Library:SetBlockInput(false)
        local btn = Instance.new("TextButton")
        btn.Size = UDim2.fromOffset(60, 32)
        btn.Position = UDim2.new(0, 10, 0, 320)
        btn.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
        btn.TextColor3 = Color3.new(1, 1, 1)
        btn.Text = "UE"
        btn.Parent = gethui()
        btn.MouseButton1Click:Connect(function()
            Library:Toggle()
        end)
    else
        Library:Toggle()
    end

    return Library
end

-- ============ 6. 실행 ============
local okInit, err = pcall(initialize, Library)
if not okInit then
    warn("[UE] 초기화 실패:", err)
end

getgenv().UE_LOADED = true
```!
