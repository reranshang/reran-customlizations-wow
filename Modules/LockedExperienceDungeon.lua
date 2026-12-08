local _, ns = ...

local Assistant = {}
ns.LockedExperienceDungeon = Assistant

local settings, menu, statusListener
local status = "功能未启用。"
local eventFrame = CreateFrame("Frame")
local timers = {}
local generation = 0
local initialized = false
local queueAttempt, incomingInvite, sentInvite, proposal, entryClick
local leavingHome = false
local roleBusy = false
local hooked = {}
local roles = { TANK = "坦克", HEALER = "治疗", DAMAGER = "输出" }
local tankClasses = {
    WARRIOR = true, PALADIN = true, DEATHKNIGHT = true,
    MONK = true, DRUID = true, DEMONHUNTER = true,
}
local healerClasses = {
    PALADIN = true, PRIEST = true, SHAMAN = true,
    MONK = true, DRUID = true, EVOKER = true,
}
local LEAVE_DIALOG = "RRC_LOCKED_XP_LEAVE_INSTANCE"
local UpdateMenu, InstallHooks, UpdateProposal, TryRoleCheck, TryAcceptInvite, TryInviteConfirmation

local function IsPublic(value)
    return not (ns.IsSecretValue and ns.IsSecretValue(value))
end

local function IsString(value)
    return IsPublic(value) and type(value) == "string"
end

function Assistant.IsRoleAvailable(role)
    if role == "DAMAGER" then return true end
    local _, class = UnitClass("player")
    if not IsString(class) then return false end
    -- 按职业限制选择，不要求当前专精就是所选职责。
    return (role == "TANK" and tankClasses[class] == true)
        or (role == "HEALER" and healerClasses[class] == true)
end

local function CleanName(value)
    if not IsString(value) then return "" end
    value = value:match("^%s*(.-)%s*$")
    if #value > 128 or value:find("[|%c]") then return "" end
    return value
end

local function CanonicalName(value)
    value = CleanName(value)
    if value == "" then return nil end
    local name, realm = value:match("^([^-]+)%-(.+)$")
    if not name then
        name = value
        realm = GetNormalizedRealmName and GetNormalizedRealmName() or GetRealmName()
    end
    if not IsString(realm) or realm == "" then return nil end
    return string.lower(name .. "-" .. realm:gsub("%s+", ""))
end

local function MatchesName(first, second)
    local name = CanonicalName(first)
    return name ~= nil and name == CanonicalName(second)
end

local function UnitName(unit)
    local name, realm = UnitFullName(unit)
    if not IsString(name) or name == "" then return nil end
    if IsString(realm) and realm ~= "" then return name .. "-" .. realm end
    return name
end

local function NameFromGUID(guid)
    if not IsPublic(guid) or type(GetPlayerInfoByGUID) ~= "function" then return nil end
    local ok, _, _, _, _, _, name, realm = pcall(GetPlayerInfoByGUID, guid)
    if not ok or not IsString(name) or name == "" then return nil end
    if IsString(realm) and realm ~= "" then return name .. "-" .. realm end
    return name
end

local function Supported()
    return type(GetNumRandomDungeons) == "function" and type(GetLFGRandomDungeonInfo) == "function"
        and type(IsLFGDungeonJoinable) == "function" and type(GetLFGMode) == "function"
        and C_PartyInfo and type(C_PartyInfo.InviteUnit) == "function"
        and type(C_PartyInfo.LeaveParty) == "function" and LE_LFG_CATEGORY_LFD ~= nil
end

local function Active()
    return settings and settings.enabled and Supported()
end

local function SetStatus(text, announce)
    status = text
    if menu then menu.status:SetText(text) end
    if statusListener then statusListener(text) end
    if announce then print("|cff78baffRRC 锁经验副本助手：|r" .. text) end
end

local function CancelTimer(key)
    if timers[key] then
        timers[key]:Cancel()
        timers[key] = nil
    end
end

local function Schedule(key, delay, callback)
    if not Active() then return end
    CancelTimer(key)
    local token = generation
    timers[key] = C_Timer.NewTimer(delay, function()
        timers[key] = nil
        if token == generation and Active() then callback() end
    end)
end

local function InInstanceGroup()
    return IsInGroup(LE_PARTY_CATEGORY_INSTANCE)
end

local function FindHomeMember(name)
    if not IsInGroup(LE_PARTY_CATEGORY_HOME) or InInstanceGroup()
        or IsInRaid(LE_PARTY_CATEGORY_HOME) then return nil end
    for i = 1, GetNumGroupMembers(LE_PARTY_CATEGORY_HOME) - 1 do
        local unit = "party" .. i
        if MatchesName(UnitName(unit), name) then return unit end
    end
end

local function HasExpectedLeader()
    if not settings or settings.leaderName == "" or InInstanceGroup()
        or not IsInGroup(LE_PARTY_CATEGORY_HOME) or IsInRaid(LE_PARTY_CATEGORY_HOME) then return false end
    local unit = FindHomeMember(settings.leaderName)
    return unit and ns.SafeUnitBoolean(UnitIsGroupLeader, unit, LE_PARTY_CATEGORY_HOME) == true
end

local function QueueMode()
    local mode = GetLFGMode(LE_LFG_CATEGORY_LFD)
    return IsString(mode) and mode or nil
end

local function QueueIsBusy()
    local mode = QueueMode()
    return mode == "queued" or mode == "rolecheck" or mode == "suspended"
        or mode == "listed" or mode == "proposal"
end

local function IsDungeon(dungeonID)
    if type(GetLFGDungeonInfo) ~= "function" then return false end
    local subtype = select(3, GetLFGDungeonInfo(dungeonID))
    return IsPublic(subtype) and type(subtype) == "number"
        and (subtype == LFG_SUBTYPEID_DUNGEON or subtype == LFG_SUBTYPEID_HEROIC)
end

local function GetDungeons()
    local entries = {}
    if not Supported() then return entries end
    local count = ns.SafeUnitNumber(GetNumRandomDungeons) or 0
    for i = 1, count do
        local id, name = GetLFGRandomDungeonInfo(i)
        if IsPublic(id) and type(id) == "number" and id > 0 and IsString(name) and IsDungeon(id) then
            local _, available = IsLFGDungeonJoinable(id)
            local subtype = select(3, GetLFGDungeonInfo(id))
            local holiday = select(15, GetLFGDungeonInfo(id))
            local timewalking = select(18, GetLFGDungeonInfo(id))
            if IsPublic(available) and available and IsPublic(holiday) and IsPublic(timewalking)
                and (holiday or timewalking or subtype == LFG_SUBTYPEID_DUNGEON) then
                entries[#entries + 1] = { id = id, name = name, timewalking = timewalking == true }
            end
        end
    end
    return entries
end

local function RestoreProposal()
    CancelTimer("proposal")
    if proposal then
        if proposal.button then
            proposal.button:SetText(proposal.text)
            proposal.button:SetEnabled(proposal.enabled)
        end
        proposal = nil
    end
end

local function ResetRuntime()
    generation = generation + 1
    RestoreProposal()
    for key in pairs(timers) do CancelTimer(key) end
    queueAttempt, incomingInvite, sentInvite, entryClick = nil, nil, nil, nil
    leavingHome = false
    StaticPopup_Hide(LEAVE_DIALOG)
end

local function IdleStatus()
    if not settings.enabled then return "功能未启用。" end
    if not Supported() then return "当前客户端不支持随机地下城接口。" end
    if settings.isLeader then
        return settings.twinkName == "" and "请填写傲天角色ID。" or "队长：准备排本，先移除傲天再入队邀请。"
    elseif settings.isTwink then
        return settings.leaderName == "" and "请填写队长角色ID。" or "傲天：等待指定队长邀请；请提前锁定经验。"
    end
    return "普通队员：可确认职责、传送或退出副本队伍；排本需选择队长身份。"
end

local function ClickButton(button)
    if not button or not button:IsEnabled() then return false end
    return pcall(button.Click, button)
end

local function PopupAcceptButton(popup)
    if type(popup.GetButton1) == "function" then return popup:GetButton1() end
    return popup.Button1 or popup.button1 or _G[popup:GetName() .. "Button1"]
end

local function SelectPopupRole(prefix)
    local buttons = {
        TANK = _G[prefix .. "RoleButtonTank"],
        HEALER = _G[prefix .. "RoleButtonHealer"],
        DAMAGER = _G[prefix .. "RoleButtonDPS"],
    }
    local selected = buttons[settings.role]
    if not selected or not selected.checkButton or not selected.checkButton:IsEnabled()
        or selected.permDisabled or (selected.lockedIndicator and selected.lockedIndicator:IsShown()) then
        SetStatus("所选" .. roles[settings.role] .. "职责当前不可用，请手动处理职责弹窗。")
        return false
    end
    for role, button in pairs(buttons) do
        if button.checkButton then button.checkButton:SetChecked(role == settings.role) end
    end
    return true
end

local function ApplyQueueRole()
    if not settings.autoConfirmRole then return true end
    if type(SetLFGRoles) ~= "function" or type(GetLFGRoles) ~= "function" then return false end
    if C_LFGList and type(C_LFGList.GetAvailableRoles) == "function" then
        local tank, healer, damage = C_LFGList.GetAvailableRoles()
        local available = { TANK = tank, HEALER = healer, DAMAGER = damage }
        if not IsPublic(available[settings.role]) or not available[settings.role] then
            SetStatus("本角色不能使用所选" .. roles[settings.role] .. "职责，请修改设置。", true)
            return false
        end
    end
    local leader = GetLFGRoles()
    if not IsPublic(leader) then return false end
    local ok = pcall(SetLFGRoles, leader == true, settings.role == "TANK",
        settings.role == "HEALER", settings.role == "DAMAGER")
    if ok and type(LFG_UpdateAllRoleCheckboxes) == "function" then LFG_UpdateAllRoleCheckboxes() end
    return ok
end

local function EnsureFinder()
    if not _G.LFDQueueFrame and C_AddOns and type(C_AddOns.LoadAddOn) == "function" then
        pcall(C_AddOns.LoadAddOn, "Blizzard_GroupFinder")
    end
    InstallHooks()
    return _G.LFDQueueFrame and type(LFDQueueFrame_SetType) == "function"
        and _G.LFDQueueFrameFindGroupButton
end

local function RequestDungeonInfo()
    if Supported() and type(RequestLFDPlayerLockInfo) == "function" then RequestLFDPlayerLockInfo() end
end

local function FailQueue(text)
    queueAttempt = nil
    CancelTimer("queue")
    SetStatus(text, true)
    if UpdateMenu then UpdateMenu() end
end

local function CheckQueue(queueStatusUpdated)
    if not queueAttempt or not Active() then return end
    local attempt = queueAttempt
    if queueStatusUpdated then attempt.queueStatusUpdated = true end
    if InInstanceGroup() or IsInRaid(LE_PARTY_CATEGORY_HOME)
        or (IsInGroup(LE_PARTY_CATEGORY_HOME)
            and not UnitIsGroupLeader("player", LE_PARTY_CATEGORY_HOME)) then
        FailQueue("队伍状态已改变，已取消排队后补邀。")
        return
    end
    local mode = QueueMode()
    -- 和 Long 一样，首次队列状态更新就补邀，不等待正式进入 queued。
    if attempt.queueStatusUpdated then
        if InCombatLockdown() then
            Schedule("queue", 0.2, CheckQueue)
            return
        end
        if LFDQueueFrame.type ~= attempt.dungeonID or not MatchesName(settings.twinkName, attempt.target) then
            FailQueue("排队目标已改变，已取消补邀。")
            return
        end
        if FindHomeMember(attempt.target) then
            FailQueue("傲天已在队伍中；未重复邀请。")
            return
        end
        if not C_PartyInfo.CanInvite() or GetNumGroupMembers(LE_PARTY_CATEGORY_HOME) >= 5 then
            FailQueue("排队已启动，但当前无法邀请傲天，请检查队长权限和队伍人数。")
            return
        end
        queueAttempt = nil
        CancelTimer("queue")
        sentInvite = { target = attempt.target, expires = GetTime() + 30 }
        local ok = pcall(C_PartyInfo.InviteUnit, attempt.target)
        if ok then SetStatus("收到首次队列状态更新，已发送傲天邀请请求。", true)
        else sentInvite = nil; SetStatus("邀请请求未能执行，请手动邀请傲天。", true) end
        UpdateMenu()
        Schedule("confirmation", 0.1, TryInviteConfirmation)
    elseif GetTime() - attempt.started >= 90 then
        FailQueue("等待队列状态更新超时，已取消自动补邀；请检查系统队列和职责确认。")
    else
        if mode then attempt.sawMode = true end
        if attempt.sawMode and not mode then
            FailQueue("排队已取消或失败，已取消自动补邀。")
        else
            Schedule("queue", 0.2, CheckQueue)
        end
    end
end

function Assistant.StartQueue()
    if not Active() or not settings.isLeader then return end
    if InCombatLockdown() then SetStatus("战斗中不能操作排队菜单。", true); return end
    if InInstanceGroup() then SetStatus("请先退出副本队伍，再开始下一轮排队。", true); return end
    if IsInRaid(LE_PARTY_CATEGORY_HOME) then SetStatus("请使用普通小队，不要使用团队。", true); return end
    if IsInGroup(LE_PARTY_CATEGORY_HOME) and not UnitIsGroupLeader("player", LE_PARTY_CATEGORY_HOME) then
        SetStatus("本角色不是当前小队队长。", true); return
    end
    if settings.twinkName == "" or MatchesName(settings.twinkName, UnitName("player")) then
        SetStatus("请填写其他角色的傲天角色ID。", true); return
    end
    if queueAttempt or QueueIsBusy() then SetStatus("当前已有队列，请先取消排队。", true); return end
    ResetRuntime()
    local unit = FindHomeMember(settings.twinkName)
    if unit then
        local ok = pcall(UninviteUnit, settings.twinkName)
        SetStatus(ok and "已请求移除傲天；待其离队后再次点击排本。" or "移除傲天失败，请手动处理。", true)
        return
    end
    local selected
    for _, entry in ipairs(GetDungeons()) do
        if entry.id == settings.dungeonID then selected = entry; break end
    end
    if not selected then RequestDungeonInfo(); SetStatus("请选择当前可用的随机副本类别。", true); return end
    local allAvailable = IsLFGDungeonJoinable(selected.id)
    if not IsPublic(allAvailable) or not allAvailable then
        SetStatus("队伍中有人不能排所选副本，请检查系统随机本界面。", true); return
    end
    if not EnsureFinder() then SetStatus("无法加载暴雪随机本界面。", true); return end
    if not ApplyQueueRole() then return end
    LFDQueueFrame_SetType(selected.id)
    if type(LFDQueueFrameFindGroupButton_Update) == "function" then LFDQueueFrameFindGroupButton_Update() end
    if not LFDQueueFrameFindGroupButton:IsEnabled() then
        SetStatus("系统排队按钮不可用，请检查副本资格及职责设置。", true); return
    end
    queueAttempt = { dungeonID = selected.id, target = settings.twinkName, started = GetTime() }
    SetStatus("正在启动排队，首次队列状态更新时邀请傲天。")
    if not ClickButton(LFDQueueFrameFindGroupButton) then FailQueue("系统排队操作未能执行。"); return end
    if queueAttempt then Schedule("queue", 0.1, CheckQueue) end
    UpdateMenu()
end

function Assistant.CancelQueue()
    if not Active() or not settings.isLeader then return end
    if InCombatLockdown() then SetStatus("战斗中不能取消排队。", true); return end
    ResetRuntime()
    local mode = QueueMode()
    if mode == "queued" or mode == "rolecheck" or mode == "listed" or mode == "suspended" then
        pcall(LeaveLFG, LE_LFG_CATEGORY_LFD)
        SetStatus("已请求取消随机本排队，并清理自动补邀。", true)
    else
        SetStatus("已清理自动补邀；如有进本提案，请在系统弹窗中取消。", true)
    end
    UpdateMenu()
end

TryRoleCheck = function()
    if roleBusy or not Active() or not settings.autoConfirmRole or InCombatLockdown()
        or not LFDRoleCheckPopup or not LFDRoleCheckPopup:IsShown() then return end
    local progress, _, _, category, _, battleground = GetLFGRoleUpdate()
    if not IsPublic(progress) or not progress or not IsPublic(category)
        or category ~= LE_LFG_CATEGORY_LFD or not IsPublic(battleground) or battleground then return end
    if settings.isTwink and not HasExpectedLeader() then return end
    if C_LFGList and C_LFGList.GetRoleCheckInfo and C_LFGList.GetRoleCheckInfo() then return end
    roleBusy = true
    if SelectPopupRole("LFDRoleCheckPopup") then
        LFDRoleCheckPopup_UpdateAcceptButton()
        if ClickButton(LFDRoleCheckPopupAcceptButton) then SetStatus("已按" .. roles[settings.role] .. "职责确认。") end
    end
    roleBusy = false
end

TryAcceptInvite = function()
    if not Active() or not settings.isTwink or not incomingInvite then return end
    if incomingInvite.expires < GetTime() or not MatchesName(incomingInvite.name, settings.leaderName) then
        incomingInvite = nil; return
    end
    if InCombatLockdown() then
        incomingInvite = nil
        SetStatus("收到指定队长邀请；战斗中请手动接受。", true)
        return
    end
    for _, which in ipairs({ "PARTY_INVITE", "PARTY_INVITE_XREALM" }) do
        local popup = StaticPopup_FindVisible(which)
        if popup and ClickButton(PopupAcceptButton(popup)) then
            incomingInvite = nil
            SetStatus("已确认指定队长的邀请。", true)
            return
        end
    end
    if LFGInvitePopup and LFGInvitePopup:IsShown() then
        if settings.autoConfirmRole then
            if not SelectPopupRole("LFGInvitePopup") then return end
            LFGInvitePopup_UpdateAcceptButton()
        end
        if ClickButton(LFGInvitePopupAcceptButton) then
            incomingInvite = nil
            SetStatus("已确认指定队长的邀请。", true)
            return
        end
        SetStatus("指定队长的邀请需要职责选择，请手动选择或开启自动确认职责。")
    end
    Schedule("invite", 0.1, TryAcceptInvite)
end

TryInviteConfirmation = function()
    if not Active() or not settings.isLeader or not sentInvite or InCombatLockdown() then return end
    if sentInvite.expires < GetTime() then sentInvite = nil; return end
    local popup = StaticPopup_FindVisible("GROUP_INVITE_CONFIRMATION")
    if popup and IsPublic(popup.data) and type(GetInviteConfirmationInfo) == "function" then
        local _, name, guid = GetInviteConfirmationInfo(popup.data)
        if MatchesName(NameFromGUID(guid) or name, sentInvite.target) then
            ClickButton(PopupAcceptButton(popup))
        end
    end
end

local function ConfirmHomeLeave()
    if not leavingHome then return end
    if not IsInGroup(LE_PARTY_CATEGORY_HOME) then
        leavingHome = false
        CancelTimer("leave")
        SetStatus("已离开副本外队伍。", true)
    end
end

local function LeaveHomeAfterEntry()
    local click = entryClick
    entryClick = nil
    if not click or click.generation ~= generation or not Active() or not settings.isTwink then return end
    if not IsInGroup(LE_PARTY_CATEGORY_HOME) then return end
    -- 和 Long 方法 B 一样，在手动接受进本提案之后只退出 HOME，绝不退出 INSTANCE。
    leavingHome = true
    for _ = 1, 3 do pcall(C_PartyInfo.LeaveParty, LE_PARTY_CATEGORY_HOME) end
    ConfirmHomeLeave()
    if leavingHome then
        SetStatus("已请求离开副本外队伍，等待服务器确认。")
        Schedule("leave", 3, function()
            ConfirmHomeLeave()
            if leavingHome then
                leavingHome = false
                SetStatus("仍在副本外队伍中，请检查离队结果及经验惩罚。", true)
            end
        end)
    end
end

UpdateProposal = function()
    if not Active() or not settings.isTwink or not LFGDungeonReadyDialog
        or not LFGDungeonReadyDialog:IsShown() then RestoreProposal(); return end
    local exists, id, _, _, _, _, _, responded, _, _, count = GetLFGProposal()
    if not IsPublic(exists) or not exists or not IsPublic(responded) or responded
        or not IsPublic(id) or not IsPublic(count) or type(count) ~= "number" or count < 2
        or not IsDungeon(id) or not HasExpectedLeader() then RestoreProposal(); return end
    local button = LFGDungeonReadyDialog.enterButton or LFGDungeonReadyDialogEnterDungeonButton
    if not button then return end
    if proposal and proposal.id ~= id then RestoreProposal() end
    if not proposal then
        proposal = { id = id, button = button, text = button:GetText(), enabled = button:IsEnabled() }
    end
    local accepted = 0
    for i = 1, count do
        local ready = select(5, GetLFGProposalMember(i))
        if not IsPublic(ready) then RestoreProposal(); return end
        if ready then accepted = accepted + 1 end
    end
    local remaining = count - accepted
    if remaining > 1 then
        proposal.since = nil
        proposal.canEnter = false
        button:SetText("未准备人数：" .. (remaining - 1))
        button:Disable()
    else
        proposal.since = proposal.since or GetTime()
        proposal.canEnter = GetTime() - proposal.since >= 2
        button:SetText(proposal.canEnter and "进入副本" or "请稍候…")
        button:SetEnabled(proposal.canEnter)
    end
    if not timers.proposal then
        local token = generation
        timers.proposal = C_Timer.NewTicker(0.1, function()
            if token ~= generation then CancelTimer("proposal"); return end
            UpdateProposal()
        end)
    end
end

local function Hook(frame, script, callback)
    if not frame then return end
    hooked[frame] = hooked[frame] or {}
    if hooked[frame][script] then return end
    hooked[frame][script] = true
    frame:HookScript(script, callback)
end

InstallHooks = function()
    if not Active() then return end
    local button = LFGDungeonReadyDialog and LFGDungeonReadyDialog.enterButton
        or LFGDungeonReadyDialogEnterDungeonButton
    Hook(button, "PreClick", function()
        entryClick = nil
        if Active() and settings.isTwink and proposal and proposal.canEnter
            and button:IsEnabled() and HasExpectedLeader() then
            entryClick = { generation = generation }
        end
    end)
    Hook(button, "OnClick", LeaveHomeAfterEntry)
    Hook(LFGDungeonReadyDialog, "OnShow", function() Schedule("proposalUpdate", 0, UpdateProposal) end)
    Hook(LFGDungeonReadyDialog, "OnHide", RestoreProposal)
    Hook(LFDRoleCheckPopup, "OnShow", function() Schedule("role", 0.1, TryRoleCheck) end)
    Hook(LFDRoleCheckPopup, "OnHide", function() CancelTimer("role") end)
    Hook(LFGInvitePopup, "OnShow", function() Schedule("invite", 0.1, TryAcceptInvite) end)
end

local function SaveMenuPosition()
    local x, y = menu:GetCenter()
    local parentX, parentY = UIParent:GetCenter()
    if x and y and parentX and parentY then
        settings.x = ns.NormalizeCoordinate(x - parentX, 0)
        settings.y = ns.NormalizeCoordinate(y - parentY, 0)
    end
end

local function BindDrag(frame)
    frame:EnableMouse(true)
    frame:RegisterForDrag("RightButton")
    Hook(frame, "OnDragStart", function()
        if not InCombatLockdown() then menu:StartMoving() end
    end)
    Hook(frame, "OnDragStop", function()
        menu:StopMovingOrSizing()
        SaveMenuPosition()
    end)
end

local function CreateMenu()
    menu = CreateFrame("Frame", "RRCXPLockedDungeonMenu", UIParent)
    menu:SetSize(238, 294)
    menu:SetFrameStrata("DIALOG")
    menu:SetMovable(true)
    menu:SetClampedToScreen(true)
    menu:SetPoint("CENTER", UIParent, "CENTER", settings.x, settings.y)
    ns.CreateSolidTexture(menu, "BACKGROUND", 0.045, 0.05, 0.065, 0.96):SetAllPoints()
    ns.AddBorder(menu, 1, 0.34, 0.36, 0.42, 1)
    BindDrag(menu)
    local header = CreateFrame("Frame", nil, menu)
    header:SetPoint("TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", -1, -1)
    header:SetHeight(30)
    ns.CreateSolidTexture(header, "BACKGROUND", 0.09, 0.10, 0.13, 1):SetAllPoints()
    BindDrag(header)
    local title = header:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    title:SetPoint("CENTER")
    title:SetText("锁经验副本助手")
    local dropdown = CreateFrame("DropdownButton", nil, menu, "WowStyle1DropdownTemplate")
    dropdown:SetPoint("TOPLEFT", 12, -38)
    dropdown:SetWidth(214)
    menu.dropdown = dropdown
    BindDrag(dropdown)
    dropdown:SetupMenu(function(_, root)
        local entries = GetDungeons()
        if #entries == 0 then root:CreateTitle("没有可用的随机副本") end
        for _, entry in ipairs(entries) do
            root:CreateRadio(entry.name, function(id) return settings.dungeonID == id end, function(id)
                settings.dungeonID = id
                UpdateMenu()
            end, entry.id)
        end
    end)
    local actions = {
        { "排本", Assistant.StartQueue },
        { "取消排队", Assistant.CancelQueue },
        { "传送", function()
            if not Active() or InCombatLockdown() or not InInstanceGroup() then return end
            local ok = pcall(LFGTeleport, IsInLFGDungeon())
            if not ok then SetStatus("传送请求未能执行，请使用系统传送按钮。", true) end
        end },
        { "退出副本队伍", function()
            if Active() and not InCombatLockdown() and InInstanceGroup() then
                StaticPopup_Show(LEAVE_DIALOG, nil, nil, generation)
            end
        end },
    }
    menu.buttons = {}
    for i, action in ipairs(actions) do
        local button = CreateFrame("Button", nil, menu, "UIPanelButtonTemplate")
        button:SetPoint("TOPLEFT", 12, -76 - (i - 1) * 32)
        button:SetSize(214, 26)
        button:SetText(action[1])
        button:RegisterForClicks("LeftButtonUp")
        button:SetScript("OnClick", action[2])
        BindDrag(button)
        menu.buttons[i] = button
    end
    local text = menu:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    text:SetPoint("TOPLEFT", 12, -210)
    text:SetPoint("RIGHT", -12, 0)
    text:SetJustifyH("LEFT")
    text:SetWordWrap(true)
    menu.status = text
    local hint = menu:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("BOTTOM", 0, 9)
    hint:SetText("鼠标右键拖动\n通过/RRC 锁经验副本助手进行开关")
    menu:SetScript("OnShow", function() RequestDungeonInfo(); UpdateMenu() end)
    menu:SetScript("OnHide", function() dropdown:CloseMenu() end)
end

UpdateMenu = function()
    if not menu then return end
    local entries, selected = GetDungeons()
    if settings.dungeonID == 0 and #entries > 0 then
        local choice = entries[1]
        for _, entry in ipairs(entries) do if entry.timewalking then choice = entry; break end end
        settings.dungeonID = choice.id
    end
    for _, entry in ipairs(entries) do if entry.id == settings.dungeonID then selected = entry; break end end
    menu.dropdown:OverrideText(selected and selected.name or "选择可用随机副本")
    local active = Active() and not InCombatLockdown()
    local busy = Supported() and QueueIsBusy()
    menu.dropdown:SetEnabled(active and settings.isLeader and not queueAttempt and not busy)
    menu.buttons[1]:SetEnabled(active and settings.isLeader and not queueAttempt and not busy)
    menu.buttons[2]:SetEnabled(active and settings.isLeader)
    menu.buttons[3]:SetEnabled(active and InInstanceGroup())
    menu.buttons[4]:SetEnabled(active and InInstanceGroup())
    menu.status:SetText(status)
end

StaticPopupDialogs[LEAVE_DIALOG] = {
    text = "确定退出随机副本队伍吗？退出后将离开当前副本。",
    button1 = "确认", button2 = "取消", timeout = 0, whileDead = true, hideOnEscape = true,
    OnAccept = function(_, token)
        if token == generation and Active() and InInstanceGroup() and not InCombatLockdown() then
            ResetRuntime()
            local ok = pcall(C_PartyInfo.LeaveParty, LE_PARTY_CATEGORY_INSTANCE)
            SetStatus(ok and "已请求退出副本队伍。" or "退出副本队伍请求失败。", true)
        end
    end,
}

function Assistant.InitializeSettings(database)
    if type(database.lockedExperienceDungeon) ~= "table" then database.lockedExperienceDungeon = {} end
    settings = database.lockedExperienceDungeon
    settings.enabled = settings.enabled == true
    settings.isTwink = settings.isTwink == true
    settings.isLeader = settings.isLeader == true and not settings.isTwink
    settings.twinkName = CleanName(settings.twinkName)
    settings.leaderName = CleanName(settings.leaderName)
    if type(settings.autoConfirmRole) ~= "boolean" then settings.autoConfirmRole = true end
    if not Assistant.IsRoleAvailable(settings.role) then settings.role = "DAMAGER" end
    if type(settings.menuShown) ~= "boolean" then settings.menuShown = true end
    settings.x = ns.NormalizeCoordinate(settings.x, 0)
    settings.y = ns.NormalizeCoordinate(settings.y, 0)
    settings.dungeonID = ns.NormalizeInteger(settings.dungeonID, 0, 0, 2147483647)
end

function Assistant.GetSettings() return settings end
function Assistant.GetStatus() return status end
function Assistant.SetStatusListener(callback) statusListener = callback end

function Assistant.ShowMenu()
    if not settings.enabled then return end
    settings.menuShown = true
    if not menu then CreateMenu() end
    menu:Show()
    UpdateMenu()
end

function Assistant.HideMenu()
    settings.menuShown = false
    if menu then menu:Hide() end
end

function Assistant.SetEnabled(enabled)
    settings.enabled = enabled == true
    ResetRuntime()
    eventFrame:UnregisterAllEvents()
    if initialized then eventFrame:RegisterEvent("ADDON_LOADED") end
    if Active() then
        for _, event in ipairs({ "LFG_QUEUE_STATUS_UPDATE", "LFG_UPDATE", "LFG_UPDATE_RANDOM_INFO",
            "LFG_ROLE_CHECK_SHOW", "LFG_ROLE_CHECK_ROLE_CHOSEN", "LFG_ROLE_CHECK_HIDE", "LFG_ROLE_UPDATE",
            "LFG_PROPOSAL_SHOW", "LFG_PROPOSAL_UPDATE", "LFG_PROPOSAL_DONE", "LFG_PROPOSAL_FAILED",
            "LFG_PROPOSAL_SUCCEEDED", "PARTY_INVITE_REQUEST", "PARTY_INVITE_CANCEL", "GROUP_INVITE_CONFIRMATION",
            "GROUP_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD", "PLAYER_LEVEL_UP", "PLAYER_REGEN_DISABLED",
            "PLAYER_REGEN_ENABLED" }) do
            eventFrame:RegisterEvent(event)
        end
        EnsureFinder()
        RequestDungeonInfo()
    end
    SetStatus(IdleStatus())
    if settings.enabled and settings.menuShown then Assistant.ShowMenu()
    elseif menu then menu:Hide() end
    UpdateMenu()
end

function Assistant.SetIdentity(identity, checked)
    if identity == "twink" then
        settings.isTwink = checked == true
        if settings.isTwink then settings.isLeader = false end
    elseif identity == "leader" then
        settings.isLeader = checked == true
        if settings.isLeader then settings.isTwink = false end
    end
    Assistant.SetEnabled(settings.enabled)
end

function Assistant.SetCharacterName(key, text)
    if key ~= "twinkName" and key ~= "leaderName" then return end
    local name = CleanName(text)
    if settings[key] == name then return end
    settings[key] = name
    Assistant.SetEnabled(settings.enabled)
end

function Assistant.SetAutoConfirmRole(enabled)
    settings.autoConfirmRole = enabled == true
    CancelTimer("role")
    if settings.autoConfirmRole and Active() then Schedule("role", 0.1, TryRoleCheck) end
end

function Assistant.SetRole(role)
    if not Assistant.IsRoleAvailable(role) then return end
    settings.role = role
    if Active() and settings.autoConfirmRole then Schedule("role", 0.1, TryRoleCheck) end
end

function Assistant.OnDisplayChanged()
    if menu then
        menu:ClearAllPoints()
        menu:SetPoint("CENTER", UIParent, "CENTER", settings.x, settings.y)
    end
end

function Assistant.Initialize()
    if initialized then return end
    initialized = true
    Assistant.SetEnabled(settings.enabled)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then InstallHooks(); return end
    if not Active() then return end
    if event == "PARTY_INVITE_REQUEST" then
        incomingInvite = nil
        CancelTimer("invite")
        if settings.isTwink then
            local name, _, _, _, nativeRealm, _, _, guid = ...
            local fullName = NameFromGUID(guid)
            if not fullName and IsString(name) and (name:find("-", 1, true) or nativeRealm == true) then fullName = name end
            if MatchesName(fullName, settings.leaderName) then
                incomingInvite = { name = fullName, expires = GetTime() + 15 }
                Schedule("invite", 0.1, TryAcceptInvite)
            end
        end
    elseif event == "PARTY_INVITE_CANCEL" then
        incomingInvite = nil
        CancelTimer("invite")
    elseif event == "GROUP_INVITE_CONFIRMATION" then
        Schedule("confirmation", 0.1, TryInviteConfirmation)
    elseif event == "LFG_ROLE_CHECK_SHOW" or event == "LFG_ROLE_CHECK_ROLE_CHOSEN" or event == "LFG_ROLE_UPDATE" then
        Schedule("role", 0.1, TryRoleCheck)
    elseif event == "LFG_ROLE_CHECK_HIDE" then
        CancelTimer("role")
    elseif event == "LFG_PROPOSAL_SHOW" then
        RestoreProposal()
        Schedule("proposalUpdate", 0, UpdateProposal)
    elseif event == "LFG_PROPOSAL_UPDATE" then
        Schedule("proposalUpdate", 0, UpdateProposal)
    elseif event == "LFG_PROPOSAL_DONE" or event == "LFG_PROPOSAL_FAILED" or event == "LFG_PROPOSAL_SUCCEEDED" then
        RestoreProposal()
        if queueAttempt then FailQueue("匹配提案已经结束，已取消待执行补邀。") end
    elseif event == "GROUP_ROSTER_UPDATE" then
        ConfirmHomeLeave()
        if incomingInvite and HasExpectedLeader() then incomingInvite = nil; CancelTimer("invite") end
        if sentInvite and FindHomeMember(sentInvite.target) then sentInvite = nil end
        if queueAttempt then Schedule("queue", 0, CheckQueue) end
        Schedule("proposalUpdate", 0, UpdateProposal)
    elseif event == "PLAYER_ENTERING_WORLD" then
        RestoreProposal()
        incomingInvite = nil
        CancelTimer("invite")
        if InInstanceGroup() then queueAttempt = nil; sentInvite = nil; CancelTimer("queue") end
        ConfirmHomeLeave()
        RequestDungeonInfo()
    elseif event == "PLAYER_REGEN_DISABLED" then
        Schedule("proposalUpdate", 0, UpdateProposal)
    elseif event == "PLAYER_REGEN_ENABLED" then
        InstallHooks()
        Schedule("proposalUpdate", 0, UpdateProposal)
        Schedule("role", 0.1, TryRoleCheck)
        Schedule("confirmation", 0.1, TryInviteConfirmation)
    elseif event == "LFG_QUEUE_STATUS_UPDATE" then
        -- 首次事件当场补邀；计时器和其他事件只监测，不提前触发邀请。
        if queueAttempt then CheckQueue(true) end
    elseif event == "LFG_UPDATE" then
        if queueAttempt then CheckQueue() end
    elseif event == "PLAYER_LEVEL_UP" then
        RequestDungeonInfo()
    end
    UpdateMenu()
end)
