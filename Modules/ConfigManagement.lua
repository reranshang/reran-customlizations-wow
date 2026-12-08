local _, ns = ...

local ConfigManagement = {}
ns.ConfigManagement = ConfigManagement

local PREFIX = "RRC1:"
local FORMAT_VERSION = 1
local MAX_ENCODED_LENGTH = 1024 * 1024
local MAX_DECODED_LENGTH = 4 * 1024 * 1024
local MAX_STRING_LENGTH = 128 * 1024
local MAX_ENTRIES = 50000
local ERROR_DIALOG = "RRC_CONFIG_MANAGEMENT_ERROR"
local IMPORT_DIALOG = "RRC_CONFIG_MANAGEMENT_IMPORT"
local textBoxCount = 0

local function Map(keyType, valueType, array)
    return { keyType = keyType, valueType = valueType, array = array }
end

local color = { r = "number", g = "number", b = "number", a = "number" }
local alertRule = {
    name = "string", delay = "number", bar = "boolean", message = "boolean",
    information = "boolean", sound = "boolean", soundName = "string",
    countdown = "boolean", countdownVoice = "string", countdownSeconds = "number",
}
local scopes = {
    account = {
        name = "角色通用配置",
        modules = {
            bigwigsBarHider = {
                enabled = "boolean", onlyInDungeon = "boolean", hideExbossBarsInRaid = "boolean",
            },
            cooldownViewerSounds = { enabled = "boolean", payloadNames = Map("integer", "string") },
            partyInterruptMonitor = {
                enabled = "boolean", textureKey = "string", fontKey = "string",
                width = "number", height = "number", fontSize = "number",
                labelOffsetX = "number", timerOffsetX = "number", decimalPlaces = "number",
                showRealmName = "boolean", x = "number", y = "number",
            },
            autoInvite = {
                enabled = "boolean",
                channels = {
                    CHAT_MSG_WHISPER = "boolean", CHAT_MSG_BN_WHISPER = "boolean", CHAT_MSG_GUILD = "boolean",
                },
                strings = Map("index", "string", true),
            },
            cdmColors = {
                enabled = "boolean", buffHighlight = "boolean", reverseBuffSwipe = "boolean",
                overrideBuffColor = "boolean", buffSwipeColor = color, glowType = "string",
            },
        },
        localFields = {
            bigwigsBarHider = { "previousBarStyle", "exbossSavedBarMode", "exbossSavedTimelineBars" },
        },
    },
    character = {
        name = "角色独立配置",
        modules = {
            autoburn = {
                enabled = "boolean", duration = "number", readyColor = color, blockedColor = color,
                fullBarColor = color, showFullBar = "boolean", label = "string",
                textureKey = "string", fontKey = "string", width = "number", height = "number",
                fontSize = "number", labelOffsetX = "number", timerOffsetX = "number",
                showTimeUnit = "boolean", decimalPlaces = "number", x = "number", y = "number",
            },
            nameplateDebuffs = {
                enabled = "boolean", spellIDs = Map("index", "spell", true),
                growthDirection = "string", squaresPerRow = "number", squareSize = "number",
                noBuffColor = color, hasBuffColor = color, x = "number", y = "number",
            },
            markerAssignment = {
                enabled = "boolean", disabledMarkers = Map("marker", "boolean"),
                assignedMarker = "number", chatChannelMode = "string", allowInRaid = "boolean",
            },
            meetingStoneBlocker = {},
            bigwigsExtraAlerts = {
                enabled = "boolean", rules = Map("index", alertRule), order = Map("index", "spell", true),
            },
            lockedExperienceDungeon = {
                enabled = "boolean", isTwink = "boolean", isLeader = "boolean",
                twinkName = "string", leaderName = "string", autoConfirmRole = "boolean", role = "string",
                menuShown = "boolean", dungeonID = "number", x = "number", y = "number",
            },
        },
        localFields = { meetingStoneBlocker = { "snapshot" } },
    },
}

local function IsPublic(value)
    return not (ns.IsSecretValue and ns.IsSecretValue(value))
end

local function IsPlainTable(value)
    return IsPublic(value) and type(value) == "table"
        and not (ns.IsSecretTable and ns.IsSecretTable(value)) and getmetatable(value) == nil
end

local function IsFinite(value)
    return IsPublic(value) and type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function ValidKey(key, keyType)
    if not IsFinite(key) or key ~= math.floor(key) or math.abs(key) > 2147483647 then return false end
    if keyType == "integer" then return true end
    if keyType == "marker" then return key >= 1 and key <= 8 end
    return key >= 1
end

-- 只迁移用户设置；外部插件恢复备份及集合石快照留在目标端。
local function CopySettings(value, schema, importing, budget, depth)
    budget.remaining = budget.remaining - 1
    if budget.remaining < 0 or depth > 12 or not IsPublic(value) then
        error("配置数据过大或包含不可读取的数据", 0)
    end
    if type(schema) == "string" then
        local validType = schema == "spell" and ValidKey(value, "index") or type(value) == schema
        if not validType or (schema == "number" and not IsFinite(value))
            or (schema == "string" and #value > MAX_STRING_LENGTH) then
            error("配置字段类型或长度无效", 0)
        end
        return value
    end
    if not IsPlainTable(value) or budget.active[value] then
        error("配置表结构无效", 0)
    end
    budget.active[value] = true
    local copy, count, maximumIndex = {}, 0, 0
    for key, field in pairs(value) do
        local fieldSchema
        if schema.keyType then
            if not ValidKey(key, schema.keyType) then error("配置列表索引无效", 0) end
            fieldSchema = schema.valueType
            count = count + 1
            maximumIndex = math.max(maximumIndex, key)
        elseif IsPublic(key) and type(key) == "string" then
            fieldSchema = schema[key]
        end
        if fieldSchema then
            copy[key] = CopySettings(field, fieldSchema, importing, budget, depth + 1)
        elseif importing then
            error("配置包含未知字段，请检查 RRC 版本", 0)
        end
    end
    if schema.array and maximumIndex ~= count then error("配置列表不连续", 0) end
    budget.active[value] = nil
    return copy
end

local function CopyScope(data, scope, importing)
    return CopySettings(data, scopes[scope].modules, importing,
        { remaining = MAX_ENTRIES, active = {} }, 0)
end

local function GetDatabase(scope)
    if scope == "account" then return ReRansCustomlizationsAccountDB end
    return ReRansCustomlizationsDB
end

local function GetEncodingAPI()
    local api = _G.C_EncodingUtil
    if type(api) ~= "table" then return nil end
    for _, key in ipairs({ "SerializeCBOR", "DeserializeCBOR", "CompressString",
        "DecompressString", "EncodeBase64", "DecodeBase64" }) do
        if type(api[key]) ~= "function" then return nil end
    end
    return api
end

local function Encode(data, api)
    local serialized = api.SerializeCBOR(data)
    if type(serialized) ~= "string" or #serialized > MAX_DECODED_LENGTH then
        error("配置数据过大或无法序列化", 0)
    end
    local compressed = api.CompressString(serialized, 0) -- Enum.CompressionMethod.Deflate
    if type(compressed) ~= "string" then error("配置压缩失败", 0) end
    local encoded = api.EncodeBase64(compressed)
    if type(encoded) ~= "string" or #encoded + #PREFIX > MAX_ENCODED_LENGTH then
        error("配置数据过大或无法编码", 0)
    end
    return PREFIX .. encoded
end

local function Decode(text, scope, api)
    if type(text) ~= "string" or #text > MAX_ENCODED_LENGTH then
        error("导入字符串为空或过长", 0)
    end
    text = text:gsub("%s+", "")
    if text:sub(1, #PREFIX) ~= PREFIX then error("不是支持的 RRC 配置字符串", 0) end
    local decoded = api.DecodeBase64(text:sub(#PREFIX + 1))
    if type(decoded) ~= "string" then error("配置字符串编码无效", 0) end
    local decompressed = api.DecompressString(decoded, 0)
    if type(decompressed) ~= "string" or #decompressed > MAX_DECODED_LENGTH then
        error("配置字符串损坏或解压后过大", 0)
    end
    local payload = api.DeserializeCBOR(decompressed)
    if not IsPlainTable(payload) or payload.version ~= FORMAT_VERSION then
        error("不支持的 RRC 配置版本", 0)
    end
    if payload.scope ~= scope then error("角色通用配置与角色独立配置不能交叉导入", 0) end
    if type(payload.name) ~= "string" or not payload.name:find("%S") or #payload.name > 256
        or payload.name:find("%c") then
        error("配置名称无效", 0)
    end
    return { scope = scope, name = payload.name, data = CopyScope(payload.data, scope, true) }
end

local function ShowError(message)
    StaticPopup_Show(ERROR_DIALOG, (tostring(message):gsub("|", "||")))
end

StaticPopupDialogs[ERROR_DIALOG] = {
    text = "%s", button1 = OK, timeout = 0, whileDead = true,
    hideOnEscape = true, preferredIndex = 3,
}

StaticPopupDialogs[IMPORT_DIALOG] = {
    text = "确定要导入名称为“%s”的设置？\n\n%s\n导入后将重载界面。",
    button1 = "确定并重载", button2 = CANCEL,
    timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
    OnAccept = function(_, payload)
        if InCombatLockdown() then ShowError("战斗中不能导入配置") return end
        local current = GetDatabase(payload.scope)
        if not IsPlainTable(current) then ShowError("当前配置数据库无效，请重载界面后重试") return end
        local replacement = {}
        for key, value in pairs(current) do replacement[key] = value end
        for key in pairs(scopes[payload.scope].modules) do
            replacement[key] = payload.data[key] or {}
        end
        for moduleKey, fields in pairs(scopes[payload.scope].localFields) do
            local source = current[moduleKey]
            if IsPlainTable(source) then
                for _, key in ipairs(fields) do replacement[moduleKey][key] = source[key] end
            end
        end
        if payload.scope == "account" then
            ReRansCustomlizationsAccountDB = replacement
        else
            ReRansCustomlizationsDB = replacement
        end
        ReloadUI()
    end,
}

local function CreateButton(parent, text)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetHeight(28)
    button:SetPoint("LEFT")
    button:SetPoint("RIGHT")
    button:SetText(text)
    button:GetFontString():SetFontObject(GameFontNormalSmall)
    return button
end

local function CreateTextBox(parent, multiline)
    local box = CreateFrame("Frame", nil, parent)
    local background = ns.CreateSolidTexture(box, "BACKGROUND", 0.06, 0.065, 0.08, 1)
    background:SetAllPoints()
    ns.AddBorder(box, 1, 0.25, 0.27, 0.32, 1)
    local editBox
    if multiline then
        textBoxCount = textBoxCount + 1
        local scroll = CreateFrame("ScrollFrame", "ReRansConfigManagementTextScroll" .. textBoxCount,
            box, "UIPanelScrollFrameTemplate")
        scroll:SetPoint("TOPLEFT", 8, -8)
        scroll:SetPoint("BOTTOMRIGHT", -28, 8)
        editBox = CreateFrame("EditBox", nil, scroll)
        editBox:SetAllPoints()
        editBox:SetFontObject(ChatFontNormal)
        editBox:SetMultiLine(true)
        scroll:SetScrollChild(editBox)
        scroll:SetScript("OnSizeChanged", function(_, width)
            editBox:SetWidth(math.max(1, width))
        end)
        scroll:EnableMouse(true)
        scroll:SetScript("OnMouseUp", function() editBox:SetFocus() end)
        local function UpdateHitRect()
            if scroll:GetVerticalScrollRange() == 0 then
                editBox:SetHitRectInsets(0, 0, 0, 0)
            else
                local offset = scroll:GetVerticalScroll()
                editBox:SetHitRectInsets(0, 0, offset,
                    editBox:GetHeight() - offset - scroll:GetHeight())
            end
        end
        scroll:HookScript("OnVerticalScroll", UpdateHitRect)
        scroll:HookScript("OnScrollRangeChanged", UpdateHitRect)
        editBox:SetScript("OnTextChanged", function(self, userInput)
            if box.readOnly and userInput then
                self:SetText(box.outputText or "")
                self:HighlightText()
            end
        end)
        editBox:SetScript("OnTextSet", function(self)
            self:SetCursorPosition(self:GetNumLetters())
            self:SetCursorPosition(0)
        end)
        editBox:SetScript("OnCursorChanged", function(_, _, y, _, height)
            local offset = scroll:GetVerticalScroll()
            local top = -y
            if top < offset then
                scroll:SetVerticalScroll(math.max(0, top))
            elseif top + height > offset + scroll:GetHeight() then
                scroll:SetVerticalScroll(math.min(scroll:GetVerticalScrollRange(),
                    top + height - scroll:GetHeight()))
            end
        end)
        box.scroll = scroll
        editBox:SetMaxLetters(MAX_ENCODED_LENGTH)
    else
        editBox = CreateFrame("EditBox", nil, box)
        editBox:SetPoint("TOPLEFT", 8, -4)
        editBox:SetPoint("BOTTOMRIGHT", -8, 4)
        editBox:SetMaxLetters(80)
        editBox:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    end
    editBox:SetFontObject(ChatFontNormal)
    editBox:SetAutoFocus(false)
    editBox:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    box.editBox = editBox
    return box
end

function ConfigManagement.CreatePage(content)
    local page = CreateFrame("Frame", nil, content)
    page:SetAllPoints()
    local header = CreateFrame("Frame", nil, page)
    header:SetPoint("TOPLEFT", 4, -4)
    header:SetPoint("TOPRIGHT", -4, -4)
    header:SetHeight(22)
    local title = header:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    title:SetPoint("LEFT")
    title:SetText("配置管理")

    local scroll = CreateFrame("ScrollFrame", "ReRansConfigManagementPageScroll", page,
        "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 0, -34)
    scroll:SetPoint("BOTTOMRIGHT", -28, 8)
    local body = CreateFrame("Frame", nil, scroll)
    scroll:SetScrollChild(body)
    local textBoxHeight = 120
    local exportHeight = textBoxHeight + 80
    local importHeight = textBoxHeight + 40
    local sectionGap = 24
    local scopeKeys = { "account", "character" }
    local importOffset = #scopeKeys * (exportHeight + sectionGap)
    body:SetHeight(importOffset + #scopeKeys * (importHeight + sectionGap) - sectionGap + 12)
    scroll:SetScript("OnSizeChanged", function(_, width)
        body:SetWidth(math.max(1, width))
    end)
    body:SetWidth(math.max(1, scroll:GetWidth()))

    local editors = {}
    for index, scope in ipairs(scopeKeys) do
        local scopeKey = scope
        local exportSection = CreateFrame("Frame", nil, body)
        local exportY = -6 - (index - 1) * (exportHeight + sectionGap)
        exportSection:SetPoint("TOPLEFT", 0, exportY)
        exportSection:SetPoint("TOPRIGHT", 0, exportY)
        exportSection:SetHeight(exportHeight)
        local nameBox = CreateTextBox(exportSection, false)
        nameBox:SetPoint("TOPLEFT", 44, 0)
        nameBox:SetPoint("TOPRIGHT", 0, 0)
        nameBox:SetHeight(28)
        nameBox.editBox:SetText(scopes[scope].name)
        local nameLabel = exportSection:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        nameLabel:SetPoint("LEFT", nameBox, "LEFT", -44, 0)
        nameLabel:SetText("命名")
        local outputBox = CreateTextBox(exportSection, true)
        outputBox.readOnly = true
        outputBox:SetPoint("TOPLEFT", 0, -40)
        outputBox:SetPoint("TOPRIGHT", 0, -40)
        outputBox:SetHeight(textBoxHeight)
        local exportButton = CreateButton(exportSection, "导出" .. scopes[scope].name)
        exportButton:SetPoint("TOP", outputBox, "BOTTOM", 0, -12)

        local importSection = CreateFrame("Frame", nil, body)
        local importY = -6 - importOffset - (index - 1) * (importHeight + sectionGap)
        importSection:SetPoint("TOPLEFT", 0, importY)
        importSection:SetPoint("TOPRIGHT", 0, importY)
        importSection:SetHeight(importHeight)
        local inputBox = CreateTextBox(importSection, true)
        inputBox:SetPoint("TOPLEFT")
        inputBox:SetPoint("TOPRIGHT")
        inputBox:SetHeight(textBoxHeight)
        local importButton = CreateButton(importSection, "导入" .. scopes[scope].name)
        importButton:SetPoint("TOP", inputBox, "BOTTOM", 0, -12)
        exportButton:SetScript("OnClick", function()
            local api = GetEncodingAPI()
            if not api then ShowError("当前客户端缺少配置编解码 API") return end
            nameBox.editBox:ClearFocus()
            local name = nameBox.editBox:GetText():match("^%s*(.-)%s*$")
            if name == "" or #name > 256 or name:find("%c") then
                ShowError("请输入有效的配置名称") return
            end
            local succeeded, result = pcall(function()
                return Encode({ version = FORMAT_VERSION, scope = scopeKey, name = name,
                    data = CopyScope(GetDatabase(scopeKey), scopeKey, false) }, api)
            end)
            if not succeeded then ShowError(result) return end
            outputBox.outputText = result
            outputBox.editBox:SetText(result)
            outputBox.scroll:SetVerticalScroll(0)
            outputBox.editBox:SetFocus()
            outputBox.editBox:HighlightText()
        end)
        importButton:SetScript("OnClick", function()
            if InCombatLockdown() then ShowError("战斗中不能导入配置") return end
            local api = GetEncodingAPI()
            if not api then ShowError("当前客户端缺少配置编解码 API") return end
            local succeeded, payload = pcall(Decode, inputBox.editBox:GetText(), scopeKey, api)
            if not succeeded then ShowError(payload) return end
            inputBox.editBox:ClearFocus()
            local warning = scopeKey == "account"
                and "将覆盖现有角色通用配置，影响使用这份通用配置的所有角色。"
                or "将覆盖当前角色的独立配置，不影响其他角色的独立配置。"
            StaticPopup_Show(IMPORT_DIALOG, payload.name:gsub("|", "||"), warning, payload)
        end)
        editors[#editors + 1] = nameBox.editBox
        editors[#editors + 1] = outputBox.editBox
        editors[#editors + 1] = inputBox.editBox
    end
    local function CloseEditors()
        for _, editor in ipairs(editors) do editor:ClearFocus() end
        StaticPopup_Hide(IMPORT_DIALOG)
    end
    page:SetScript("OnHide", CloseEditors)
    return { page = page, CloseEditors = CloseEditors, OnConfigHide = CloseEditors }
end
