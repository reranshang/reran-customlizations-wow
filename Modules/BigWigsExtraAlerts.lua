local addonName, ns = ...

local NOTE_TEXTURE = "Interface\\AddOns\\" .. addonName .. "\\Media\\ExtraAlertNote"
local settings
local initialized = false
local callbackObject = {}
local registeredMessages = {}
local pending = {}
local lastReceived = {}
local eventFrame = CreateFrame("Frame")
local statusChanged
local lastError

local function IsPublic(value)
    return not (ns.IsSecretValue and ns.IsSecretValue(value))
end

local function IsPlainTable(value)
    return IsPublic(value) and type(value) == "table"
        and not (ns.IsSecretTable and ns.IsSecretTable(value))
end

local function ParseSpellID(value)
    local number = tonumber(value)
    if number and number == number and number > 0 and number < math.huge
        and number == math.floor(number) then
        return number
    end
end

local function ParseDelay(value)
    local number = tonumber(value)
    if number and number == number and number >= 0 and number < math.huge then
        return number
    end
end

local function CountdownLimit(delay)
    return math.floor(delay)
end

local function NormalizeCountdown(rule)
    local limit = CountdownLimit(rule.delay)
    local seconds = ParseDelay(rule.countdownSeconds) or 5
    rule.countdownSeconds = math.max(1, math.min(limit, math.floor(seconds)))
    if limit < 1 then rule.countdown = false end
end

local function GetCountdownVoices()
    local api = _G.BigWigsAPI
    if api and type(api.GetCountdownList) == "function" then
        local succeeded, voices = pcall(api.GetCountdownList, api)
        if succeeded and type(voices) == "table" then return voices end
    end
    return {}
end

local function NewRule()
    return {
        name = "", delay = 0, bar = true, message = true, information = false,
        sound = false, countdown = false, countdownSeconds = 5,
    }
end

local function FetchSound(name)
    local value = ns.FetchSharedMedia(ns.GetSharedMedia(), "sound", name)
    if type(value) == "string" and value ~= "" then
        return value
    end
    if type(value) == "number" and value > 0 and value < math.huge
        and value == math.floor(value) then
        return value
    end
end

local function PlayMedia(name)
    local sound = FetchSound(name)
    if sound then
        -- LSM 数字媒体是 FileDataID，不是 SoundKitID。
        pcall(PlaySoundFile, sound, "Master")
    end
end

local function GetSoundNames()
    local media = ns.GetSharedMedia()
    local names = {}
    if media then
        local succeeded, sounds = pcall(media.HashTable, media, "sound")
        if succeeded and type(sounds) == "table" then
            for name in pairs(sounds) do
                if type(name) == "string" and name ~= "" and name ~= "None"
                    and FetchSound(name) then
                    names[#names + 1] = name
                end
            end
        end
    end
    table.sort(names)
    return names
end

local function GetStatus()
    if lastError then return lastError end
    if not _G.BigWigsLoader then
        return "未加载 BigWigs；规则已保存，加载后自动接入。"
    end
    if not registeredMessages.BigWigs_Message then
        return "等待 BigWigs 消息接口就绪。"
    end
    return "收到对应技能的 BigWigs 文字提示后倒数；仅匹配可读的技能 ID。"
end

local function UpdateStatus()
    if statusChanged then statusChanged(GetStatus()) end
end

local function SendMessage(...)
    local loader = _G.BigWigsLoader
    if not loader or type(loader.SendMessage) ~= "function" then return false end
    local succeeded = pcall(loader.SendMessage, loader, ...)
    if not succeeded then
        lastError = "BigWigs 显示接口调用失败，请检查游戏内 Lua 错误。"
        UpdateStatus()
    end
    return succeeded
end

local function StopDisplays(task)
    if task.countdownOwner then
        SendMessage("BigWigs_StopCountdown", task.countdownOwner, task.text)
        task.countdownOwner = nil
    end
    if task.barText then
        SendMessage("BigWigs_StopBar", task.barOwner, task.barText)
        task.barText = nil
        task.barOwner = nil
    end
end

local function CancelPending(spellID)
    local task = pending[spellID]
    if task then
        pending[spellID] = nil
        if task.timer then task.timer:Cancel() end
        StopDisplays(task)
    end
    lastReceived[spellID] = nil
end

local function CancelAll(module)
    for spellID, task in pairs(pending) do
        if not module or task.module == module then
            CancelPending(spellID)
        end
    end
    for spellID, received in pairs(lastReceived) do
        if not module or received.module == module then
            lastReceived[spellID] = nil
        end
    end
end

local function IsModuleActive(module)
    if type(module.IsEnabled) == "function" then
        local succeeded, enabled = pcall(module.IsEnabled, module)
        if not succeeded or not IsPublic(enabled) or not enabled then return false end
    end
    if type(module.IsWiping) == "function" then
        local succeeded, wiping = pcall(module.IsWiping, module)
        if not succeeded or not IsPublic(wiping) or wiping then return false end
    end
    return true
end

local function CompleteTask(spellID, task)
    if pending[spellID] ~= task then return end
    pending[spellID] = nil
    StopDisplays(task)
    if not settings.enabled or settings.rules[spellID] ~= task.rule
        or not IsModuleActive(task.module) then
        return
    end
    if task.rule.message or task.rule.information then
        -- 沿用 Messages 插件格式；nil module/key 确保自己的输出不会再次触发规则。
        local displayTime
        if not task.rule.information then displayTime = 2 end
        SendMessage("BigWigs_Message", nil, nil, task.text, "yellow", nil,
            not task.rule.information, displayTime)
    end
    if task.rule.sound then PlayMedia(task.rule.soundName) end
end

local function OnSkillMessage(_, module, key, _, _, icon)
    if not settings or not settings.enabled or not IsPlainTable(module)
        or not IsPublic(key) or type(key) ~= "number" then
        return
    end
    local rule = settings.rules[key]
    if not rule or not rule.name:find("%S") or not IsModuleActive(module)
        or not (rule.bar or rule.message or rule.information or rule.sound or rule.countdown) then
        return
    end
    local now = GetTime()
    local received = lastReceived[key]
    if received and received.module == module and now - received.time < 0.1 then return end
    CancelPending(key)
    lastReceived[key] = { module = module, time = now }
    local task = {
        rule = rule,
        module = module,
        text = rule.name:gsub("|", "||"),
    }
    pending[key] = task
    if rule.delay == 0 then
        CompleteTask(key, task)
        return
    end
    if rule.bar then
        -- Bars 按 owner + 文字识别条；每次倒数使用独立 owner，同名规则互不覆盖。
        -- 公开创建 API 无法指定 owner，因此封装当前计时消息格式，显示文字只用信息名。
        -- 沿用当前 BigWigs 样式，包括功能4的隐藏样式，不做显示例外。
        task.barOwner = { name = "RRCExtraAlerts:" .. tostring(key) }
        task.barText = task.text
        local barIcon = IsPublic(icon) and (type(icon) == "string" or type(icon) == "number")
            and icon or 134400
        local succeeded = SendMessage("BigWigs_StartBar", task.barOwner, nil,
            task.barText, rule.delay, barIcon)
        if succeeded then
            SendMessage("BigWigs_Timer", task.barOwner, nil, rule.delay, rule.delay,
                task.barText, 0, barIcon, false, true)
        else
            StopDisplays(task)
            lastError = "BigWigs 计时条创建失败，请检查游戏内 Lua 错误。"
            UpdateStatus()
        end
    end
    if rule.countdown and CountdownLimit(rule.delay) >= 1 then
        -- 独立 owner 防止同名规则相互取消，也不改动原技能的倒数设置。
        task.countdownOwner = { name = "RRCExtraCountdown:" .. tostring(key) }
        local voice = rule.countdownVoice
        if voice and not GetCountdownVoices()[voice] then voice = nil end
        SendMessage("BigWigs_StartCountdown", task.countdownOwner, nil, task.text,
            rule.delay, nil, voice, rule.countdownSeconds)
    end
    task.timer = C_Timer.NewTimer(rule.delay, function() CompleteTask(key, task) end)
end

local function OnBossEnded(_, module)
    if IsPlainTable(module) then CancelAll(module) end
end

local function TryRegisterMessages()
    local loader = _G.BigWigsLoader
    if not loader or type(loader.RegisterMessage) ~= "function" then
        UpdateStatus()
        return
    end
    local callbacks = {
        BigWigs_Message = OnSkillMessage,
        BigWigs_OnBossWipe = OnBossEnded,
        BigWigs_OnBossWin = OnBossEnded,
        BigWigs_OnBossDisable = OnBossEnded,
        BigWigs_CoreDisabled = function() CancelAll() end,
    }
    for event, callback in pairs(callbacks) do
        if not registeredMessages[event] then
            registeredMessages[event] = pcall(loader.RegisterMessage, callbackObject, event, callback)
        end
    end
    UpdateStatus()
end

local function InitializeSettings(db)
    if not IsPlainTable(db.bigwigsExtraAlerts) then db.bigwigsExtraAlerts = {} end
    settings = db.bigwigsExtraAlerts
    if type(settings.enabled) ~= "boolean" then settings.enabled = false end
    if not IsPlainTable(settings.rules) then settings.rules = {} end
    if not IsPlainTable(settings.order) then settings.order = {} end
    for spellID, rule in pairs(settings.rules) do
        if type(spellID) ~= "number" or not ParseSpellID(spellID) or not IsPlainTable(rule) then
            settings.rules[spellID] = nil
        else
            if type(rule.name) ~= "string" then rule.name = "" end
            rule.delay = ParseDelay(rule.delay) or 0
            if type(rule.bar) ~= "boolean" then rule.bar = true end
            if type(rule.message) ~= "boolean" then rule.message = true end
            if type(rule.information) ~= "boolean" then rule.information = false end
            if rule.information then rule.message = false end
            if type(rule.sound) ~= "boolean" then rule.sound = false end
            if type(rule.soundName) ~= "string" then rule.soundName = nil end
            if type(rule.countdown) ~= "boolean" then rule.countdown = false end
            if type(rule.countdownVoice) ~= "string" then rule.countdownVoice = nil end
            NormalizeCountdown(rule)
        end
    end
    local order, seen, remaining = {}, {}, {}
    for _, spellID in ipairs(settings.order) do
        if settings.rules[spellID] and not seen[spellID] then
            seen[spellID] = true
            order[#order + 1] = spellID
        end
    end
    for spellID in pairs(settings.rules) do
        if not seen[spellID] then remaining[#remaining + 1] = spellID end
    end
    table.sort(remaining)
    for _, spellID in ipairs(remaining) do order[#order + 1] = spellID end
    settings.order = order
end

local function SetEnabled(enabled)
    settings.enabled = enabled == true
    if not settings.enabled then CancelAll() end
    lastError = nil
    TryRegisterMessages()
end

local function Initialize()
    if initialized then return end
    initialized = true
    eventFrame:RegisterEvent("ADDON_LOADED")
    eventFrame:RegisterEvent("ENCOUNTER_END")
    eventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
    TryRegisterMessages()
end

eventFrame:SetScript("OnEvent", function(_, event, addonName)
    if event == "ADDON_LOADED" then
        if addonName == "BigWigs" or addonName == "BigWigs_Core" or addonName == "BigWigs_Plugins" then
            TryRegisterMessages()
        end
    else
        CancelAll()
    end
end)

local function CreatePage(content)
    local page = CreateFrame("Frame", nil, content)
    page:SetAllPoints()
    local entries, rows = {}, {}
    local updating = false
    for _, spellID in ipairs(settings.order) do
        entries[#entries + 1] = { id = spellID, rule = settings.rules[spellID] }
    end

    ns.CreateConfigPageHeader(page, "BigWigs 额外技能提示", true)
    local enabled = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
    enabled:SetPoint("TOPLEFT", 0, -30)
    local enabledLabel = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    enabledLabel:SetPoint("LEFT", enabled, "RIGHT", 2, 0)
    enabledLabel:SetText("启用")
    enabled:SetScript("OnClick", function(self) SetEnabled(self:GetChecked()) end)

    local add = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    add:SetPoint("TOPLEFT", 4, -76)
    add:SetSize(120, 24)
    add:SetText("添加规则")
    local ruleHint = ns.CreateConfigHint(page, "技能 ID 不可重复。")
    ruleHint:SetPoint("LEFT", add, "RIGHT", 12, 0)
    ruleHint:SetPoint("RIGHT", page, "RIGHT", -4, 0)
    local status = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    status:SetPoint("TOPLEFT", 4, -110)
    status:SetJustifyH("LEFT")
    status:SetText(GetStatus())
    statusChanged = function(text) status:SetText(text) end

    local scroll = CreateFrame("ScrollFrame", nil, page, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 4, -150)
    scroll:SetPoint("BOTTOMRIGHT", -28, 8)
    local child = CreateFrame("Frame", nil, scroll)
    child:SetSize(1, 1)
    scroll:SetScrollChild(child)

    local Refresh
    local function CommitFocusedRows()
        for _, row in ipairs(rows) do
            for _, field in ipairs({ "name", "spell", "delay" }) do
                if row[field]:HasFocus() then row[field]:ClearFocus() end
            end
            row.dropdown:CloseMenu()
            row.countdownSeconds:CloseMenu()
            row.countdownVoice:CloseMenu()
        end
    end

    local function SaveOrder()
        local order = {}
        for _, entry in ipairs(entries) do
            if entry.id then order[#order + 1] = entry.id end
        end
        settings.order = order
    end

    local function RefreshSound(row)
        local name = row.entry.rule.soundName
        local text = name and name:gsub("|", "||") or "选择音效"
        if name and not FetchSound(name) then text = text .. "（未加载）" end
        if row.dropdown.OverrideText then row.dropdown:OverrideText(text)
        else row.dropdown:SetDefaultText(text) end
    end

    local function RefreshCountdown(row)
        local rule = row.entry.rule
        local available = CountdownLimit(rule.delay) >= 1
        row.checks.countdown:SetEnabled(available)
        row.checks.countdown:SetChecked(rule.countdown)
        row.countdownSeconds:SetEnabled(available)
        row.countdownVoice:SetEnabled(available)
        row.countdownSeconds:OverrideText(available and tostring(rule.countdownSeconds) .. " 秒" or "需 ≥1 秒")
        local voices = GetCountdownVoices()
        local text = "BigWigs 默认语音"
        if rule.countdownVoice then
            text = voices[rule.countdownVoice] or rule.countdownVoice .. "（未加载，使用默认）"
        end
        row.countdownVoice:OverrideText(text:gsub("|", "||"))
    end

    local function ApplyDelay(row, delay)
        local entry = row.entry
        if entry.rule.delay ~= delay and entry.id then CancelPending(entry.id) end
        entry.rule.delay = delay
        NormalizeCountdown(entry.rule)
        row.countdownSeconds:CloseMenu()
        RefreshCountdown(row)
        UpdateStatus()
    end

    local function Commit(row, field)
        if updating then return end
        local entry = row.entry
        local text = row[field]:GetText()
        if field == "spell" then
            local spellID = ParseSpellID(text)
            if not spellID then
                status:SetText("技能 ID 必须是正整数；未填 ID 的新增行尚未保存。")
            elseif settings.rules[spellID] and spellID ~= entry.id then
                status:SetText("该技能 ID 已存在；信息名可以重复，技能 ID 不可以。")
            elseif spellID ~= entry.id then
                if entry.id then
                    CancelPending(entry.id)
                    settings.rules[entry.id] = nil
                end
                entry.id = spellID
                settings.rules[spellID] = entry.rule
                SaveOrder()
                UpdateStatus()
            end
        elseif field == "delay" then
            local delay = ParseDelay(text)
            if delay then
                ApplyDelay(row, delay)
            else
                status:SetText("延迟时间必须是大于等于0的有限数字，支持小数，例如0.5。")
            end
        else
            local name = text:match("^%s*(.-)%s*$")
            if entry.rule.name ~= name and entry.id then CancelPending(entry.id) end
            entry.rule.name = name
            if name == "" then status:SetText("请填写信息名；信息名为空的规则不会触发。")
            else UpdateStatus() end
        end
        updating = true
        row.name:SetText(entry.rule.name)
        row.spell:SetText(entry.id and tostring(entry.id) or "")
        row.delay:SetText(tostring(entry.rule.delay))
        updating = false
    end

    local function AddMusicNote(button)
        if not button.Texture then
            button.Texture = button:CreateTexture(nil, "ARTWORK")
        end
        -- 菜单按钮来自对象池，每次初始化都恢复纹理，不依赖字体或旧的可见状态。
        button.Texture:SetTexture(NOTE_TEXTURE)
        button.Texture:ClearAllPoints()
        button.Texture:SetPoint("CENTER")
        button.Texture:SetSize(16, 16)
        button.Texture:SetVertexColor(1, 1, 1, 1)
        button.Texture:Show()
    end

    local function CreateRow()
        local row = CreateFrame("Frame", nil, child)
        row:SetHeight(158)
        local background = ns.CreateSolidTexture(row, "BACKGROUND", 0.12, 0.13, 0.16, 0.65)
        background:SetAllPoints()
        local labels = {}
        for _, fieldName in ipairs({ "name", "spell", "delay" }) do
            local field = fieldName
            local label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            label:SetText(field == "name" and "信息名" or field == "spell" and "技能 ID" or "延迟时间")
            labels[field] = label
            local edit = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
            edit:SetAutoFocus(false)
            edit:SetHeight(24)
            row[field] = edit
            edit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
            edit:SetScript("OnEditFocusLost", function() Commit(row, field) end)
            edit:SetScript("OnEscapePressed", function(self)
                updating = true
                if field == "name" then self:SetText(row.entry.rule.name)
                elseif field == "spell" then self:SetText(row.entry.id and tostring(row.entry.id) or "")
                else self:SetText(tostring(row.entry.rule.delay)) end
                self:ClearFocus()
                updating = false
            end)
        end
        local delete = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
        delete:SetSize(26, 24)
        delete:SetPoint("TOPRIGHT", -4, -20)
        delete:SetText("×")
        delete:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("删除规则")
            GameTooltip:Show()
        end)
        delete:SetScript("OnLeave", GameTooltip_Hide)
        delete:SetScript("OnClick", function()
            CommitFocusedRows()
            local entry = row.entry
            if entry.id then
                CancelPending(entry.id)
                settings.rules[entry.id] = nil
            end
            updating = true
            for _, field in ipairs({ "name", "spell", "delay" }) do row[field]:ClearFocus() end
            updating = false
            for index, candidate in ipairs(entries) do
                if candidate == entry then table.remove(entries, index) break end
            end
            SaveOrder()
            Refresh()
            UpdateStatus()
        end)
        row.checks = {}
        for _, option in ipairs({
            { "bar", "计时条", 2, -48 }, { "message", "醒目信息", 86, -48 },
            { "information", "信息", 194, -48 }, { "sound", "音效", 270, -48 },
            { "countdown", "倒数", 2, -116 },
        }) do
            local field = option[1]
            local check = CreateFrame("CheckButton", nil, row, "UICheckButtonTemplate")
            check:SetPoint("TOPLEFT", option[3], option[4])
            local label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
            label:SetPoint("LEFT", check, "RIGHT", 0, 0)
            label:SetText(option[2])
            check:SetScript("OnClick", function(self)
                row.entry.rule[field] = self:GetChecked() == true
                if (field == "information" or field == "message") and row.entry.rule[field] then
                    local other = field == "information" and "message" or "information"
                    row.entry.rule[other] = false
                    row.checks[other]:SetChecked(false)
                end
                if row.entry.id then CancelPending(row.entry.id) end
            end)
            row.checks[field] = check
        end
        local soundLabel = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        soundLabel:SetPoint("TOPLEFT", 6, -90)
        soundLabel:SetText("音效")
        row.dropdown = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.dropdown:SetPoint("TOPLEFT", 44, -82)
        row.dropdown:SetupMenu(function(_, rootDescription)
            rootDescription:SetScrollMode(300)
            local names = GetSoundNames()
            if #names == 0 then
                rootDescription:CreateButton("没有已注册的 SharedMedia 音效"):SetEnabled(false)
            end
            for _, name in ipairs(names) do
                local soundName = name
                local description = rootDescription:CreateRadio(soundName:gsub("|", "||"), function()
                    return row.entry.rule.soundName == soundName
                end, function()
                    row.entry.rule.soundName = soundName
                    if row.entry.id then CancelPending(row.entry.id) end
                    RefreshSound(row)
                end)
                description:AddInitializer(function(button)
                    local sample = MenuTemplates.AttachUtilityButton(button, NOTE_TEXTURE)
                    AddMusicNote(sample)
                    MenuTemplates.SetUtilityButtonTooltipText(sample, "预览音效")
                    MenuTemplates.SetUtilityButtonAnchor(sample, MenuVariants.GearButtonAnchor, button)
                    MenuTemplates.SetUtilityButtonClickHandler(sample, function() PlayMedia(soundName) end)
                end)
            end
        end)
        row.countdownSeconds = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.countdownSeconds:SetPoint("TOPLEFT", 78, -116)
        row.countdownSeconds:SetWidth(100)
        row.delay:SetScript("OnTextChanged", function(self, userInput)
            if updating or not userInput then return end
            local delay = ParseDelay(self:GetText())
            if delay then ApplyDelay(row, delay) end
        end)
        row.countdownSeconds:SetupMenu(function(_, rootDescription)
            rootDescription:SetScrollMode(300)
            for seconds = CountdownLimit(row.entry.rule.delay), 1, -1 do
                local value = seconds
                rootDescription:CreateRadio(tostring(value) .. " 秒", function()
                    return row.entry.rule.countdownSeconds == value
                end, function()
                    row.entry.rule.countdownSeconds = value
                    if row.entry.id then CancelPending(row.entry.id) end
                    RefreshCountdown(row)
                end)
            end
        end)
        row.countdownVoice = CreateFrame("DropdownButton", nil, row, "WowStyle1DropdownTemplate")
        row.countdownVoice:SetPoint("TOPLEFT", 184, -116)
        row.countdownVoice:SetupMenu(function(_, rootDescription)
            rootDescription:SetScrollMode(300)
            local function SelectVoice(voice)
                row.entry.rule.countdownVoice = voice
                if row.entry.id then CancelPending(row.entry.id) end
                RefreshCountdown(row)
            end
            rootDescription:CreateRadio("BigWigs 默认语音", function()
                return row.entry.rule.countdownVoice == nil
            end, function() SelectVoice(nil) end)
            local voices, ids = GetCountdownVoices(), {}
            for id in pairs(voices) do ids[#ids + 1] = id end
            table.sort(ids, function(a, b)
                if voices[a] == voices[b] then return a < b end
                return voices[a] < voices[b]
            end)
            for _, id in ipairs(ids) do
                local voice = id
                rootDescription:CreateRadio(voices[voice]:gsub("|", "||"), function()
                    return row.entry.rule.countdownVoice == voice
                end, function() SelectVoice(voice) end)
            end
        end)
        row.preview = CreateFrame("Button", nil, row)
        row.preview:SetSize(24, 24)
        row.preview:SetPoint("TOPRIGHT", -6, -84)
        AddMusicNote(row.preview)
        row.preview:SetScript("OnClick", function() PlayMedia(row.entry.rule.soundName) end)
        row.preview:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText("预览所选音效")
            GameTooltip:Show()
        end)
        row.preview:SetScript("OnLeave", function() GameTooltip:Hide() end)
        row:SetScript("OnSizeChanged", function(self, width)
            local nameWidth = math.max(60, width - 224)
            row.name:ClearAllPoints()
            row.name:SetPoint("TOPLEFT", 10, -20)
            row.name:SetWidth(nameWidth)
            row.spell:ClearAllPoints()
            row.spell:SetPoint("LEFT", row.name, "RIGHT", 12, 0)
            row.spell:SetWidth(90)
            row.delay:ClearAllPoints()
            row.delay:SetPoint("LEFT", row.spell, "RIGHT", 12, 0)
            row.delay:SetWidth(68)
            for _, field in ipairs({ "name", "spell", "delay" }) do
                labels[field]:ClearAllPoints()
                labels[field]:SetPoint("BOTTOMLEFT", row[field], "TOPLEFT", -4, 2)
            end
            row.dropdown:SetWidth(math.max(120, width - 80))
            row.countdownVoice:SetWidth(math.max(120, width - 190))
        end)
        return row
    end

    Refresh = function()
        updating = true
        enabled:SetChecked(settings.enabled)
        for index, entry in ipairs(entries) do
            local row = rows[index]
            if not row then row = CreateRow() rows[index] = row end
            row.entry = entry
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", 0, -(index - 1) * 166)
            row:SetWidth(child:GetWidth())
            row.name:SetText(entry.rule.name)
            row.spell:SetText(entry.id and tostring(entry.id) or "")
            row.delay:SetText(tostring(entry.rule.delay))
            for field, check in pairs(row.checks) do check:SetChecked(entry.rule[field]) end
            RefreshSound(row)
            RefreshCountdown(row)
            row:Show()
        end
        for index = #entries + 1, #rows do rows[index]:Hide() end
        child:SetHeight(math.max(1, #entries * 166))
        updating = false
    end
    add:SetScript("OnClick", function()
        CommitFocusedRows()
        entries[#entries + 1] = { rule = NewRule() }
        Refresh()
        scroll:SetVerticalScroll(math.max(0, child:GetHeight() - scroll:GetHeight()))
        rows[#entries].spell:SetFocus()
        status:SetText("新增行填写技能 ID 后保存；按回车或离开输入框应用修改。")
    end)
    scroll:SetScript("OnSizeChanged", function(self, width)
        child:SetWidth(math.max(340, width))
        for _, row in ipairs(rows) do row:SetWidth(child:GetWidth()) end
    end)
    page:SetScript("OnSizeChanged", function(self)
        status:SetWidth(math.max(100, self:GetWidth() - 8))
    end)
    page:SetScript("OnHide", function() CommitFocusedRows() end)
    child:SetWidth(math.max(340, scroll:GetWidth()))
    status:SetWidth(math.max(100, page:GetWidth() - 8))
    Refresh()
    return {
        page = page,
        Refresh = function() CommitFocusedRows() Refresh() UpdateStatus() end,
    }
end

ns.BigWigsExtraAlerts = {
    InitializeSettings = InitializeSettings,
    Initialize = Initialize,
    CreatePage = CreatePage,
}
