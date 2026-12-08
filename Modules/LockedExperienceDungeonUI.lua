local _, ns = ...
local Assistant = ns.LockedExperienceDungeon

function Assistant.CreatePage(content)
    local page = CreateFrame("Frame", nil, content)
    page:SetAllPoints()
    local Refresh
    local restoring = false
    local editors = {}
    local roles = {
        { key = "TANK", label = "坦克" },
        { key = "HEALER", label = "治疗" },
        { key = "DAMAGER", label = "输出" },
    }

    ns.CreateConfigPageHeader(page, "锁经验副本助手", true)

    local function CreateCheck(text, x, y)
        local check = CreateFrame("CheckButton", nil, page, "UICheckButtonTemplate")
        check:SetPoint("TOPLEFT", x, y)
        local label = page:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        label:SetPoint("LEFT", check, "RIGHT", 2, 0)
        label:SetText(text)
        return check
    end

    local enabled = CreateCheck("启用", 0, -30)
    local twink = CreateCheck("本角色是傲天", 0, -68)
    local leader = CreateCheck("本角色是队长", 202, -68)

    local function CreateNameEditor(key, text)
        local label = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        label:SetPoint("TOPLEFT", 4, -110)
        label:SetText(text)
        local edit = CreateFrame("EditBox", nil, page, "InputBoxTemplate")
        edit:SetPoint("TOPLEFT", 8, -130)
        edit:SetPoint("TOPRIGHT", -8, -130)
        edit:SetHeight(24)
        edit:SetMaxLetters(128)
        edit:SetAutoFocus(false)
        edit:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
        edit:SetScript("OnEditFocusLost", function(self)
            if restoring then return end
            Assistant.SetCharacterName(key, self:GetText())
            Refresh()
        end)
        edit:SetScript("OnEscapePressed", function(self)
            restoring = true
            self:SetText(Assistant.GetSettings()[key])
            self:ClearFocus()
            restoring = false
            Refresh()
        end)
        editors[key] = { edit = edit, label = label }
    end
    CreateNameEditor("twinkName", "傲天角色ID")
    CreateNameEditor("leaderName", "队长角色ID")

    local nameHint = ns.CreateConfigHint(page, "支持角色名-服务器；回车或失焦保存，Esc 恢复。")
    nameHint:SetPoint("TOPLEFT", 4, -164)
    nameHint:SetPoint("TOPRIGHT", -4, -164)

    local autoConfirm = CreateCheck("自动确认职责", 0, -192)
    local roleLabel = page:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    roleLabel:SetPoint("TOPLEFT", 4, -237)
    roleLabel:SetText("排队职责")
    local dropdown = CreateFrame("DropdownButton", nil, page, "WowStyle1DropdownTemplate")
    dropdown:SetPoint("TOPLEFT", 106, -228)
    dropdown:SetPoint("TOPRIGHT", -4, -228)
    dropdown:SetupMenu(function(_, rootDescription)
        for _, option in ipairs(roles) do
            local role = option.key
            local radio = rootDescription:CreateRadio(option.label, function()
                return Assistant.GetSettings().role == role
            end, function()
                Assistant.SetRole(role)
                Refresh()
            end)
            radio:SetEnabled(Assistant.IsRoleAvailable(role))
        end
    end)

    local function CloseEditors()
        for _, editor in pairs(editors) do
            if editor.edit:HasFocus() then editor.edit:ClearFocus() end
        end
        dropdown:CloseMenu()
    end

    enabled:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        CloseEditors()
        Assistant.SetEnabled(checked)
        Refresh()
    end)
    twink:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        CloseEditors()
        Assistant.SetIdentity("twink", checked)
        Refresh()
    end)
    leader:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        CloseEditors()
        Assistant.SetIdentity("leader", checked)
        Refresh()
    end)
    autoConfirm:SetScript("OnClick", function(self)
        local checked = self:GetChecked()
        CloseEditors()
        Assistant.SetAutoConfirmRole(checked)
        Refresh()
    end)

    local showMenu = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    showMenu:SetPoint("TOPLEFT", 4, -270)
    showMenu:SetSize(150, 24)
    showMenu:SetText("显示排队菜单")
    showMenu:SetScript("OnClick", function()
        CloseEditors()
        Assistant.ShowMenu()
        Refresh()
    end)
    local hideMenu = CreateFrame("Button", nil, page, "UIPanelButtonTemplate")
    hideMenu:SetPoint("LEFT", showMenu, "RIGHT", 12, 0)
    hideMenu:SetSize(150, 24)
    hideMenu:SetText("隐藏排队菜单")
    hideMenu:SetScript("OnClick", function()
        CloseEditors()
        Assistant.HideMenu()
        Refresh()
    end)

    local status = page:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    status:SetPoint("TOPLEFT", 4, -308)
    status:SetPoint("TOPRIGHT", -4, -308)
    status:SetJustifyH("LEFT")
    status:SetWordWrap(true)
    local function RefreshStatus()
        status:SetText(Assistant.GetStatus())
    end

    Refresh = function()
        local settings = Assistant.GetSettings()
        enabled:SetChecked(settings.enabled)
        showMenu:SetEnabled(settings.enabled)
        twink:SetChecked(settings.isTwink)
        leader:SetChecked(settings.isLeader)
        for key, editor in pairs(editors) do
            if not editor.edit:HasFocus() then editor.edit:SetText(settings[key]) end
            local shown = key == "twinkName" and settings.isLeader
                or key == "leaderName" and settings.isTwink
            editor.edit:SetShown(shown)
            editor.label:SetShown(shown)
        end
        nameHint:SetShown(settings.isLeader or settings.isTwink)
        autoConfirm:SetChecked(settings.autoConfirmRole)
        dropdown:SetEnabled(settings.autoConfirmRole)
        roleLabel:SetTextColor(settings.autoConfirmRole and 1 or 0.5,
            settings.autoConfirmRole and 1 or 0.5, settings.autoConfirmRole and 1 or 0.5)
        if not settings.autoConfirmRole then dropdown:CloseMenu() end
        for _, option in ipairs(roles) do
            if settings.role == option.key then
                if dropdown.OverrideText then dropdown:OverrideText(option.label)
                else dropdown:SetDefaultText(option.label) end
                break
            end
        end
        RefreshStatus()
    end

    if Assistant.SetStatusListener then Assistant.SetStatusListener(RefreshStatus) end
    page:SetScript("OnShow", Refresh)
    page:SetScript("OnHide", CloseEditors)
    Refresh()
    return {
        page = page,
        Refresh = Refresh,
        OnConfigHide = CloseEditors,
        CloseEditors = CloseEditors,
    }
end
