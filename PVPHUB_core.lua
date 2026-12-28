local _, PVPHUB = ...

-- Deprecated-API wrappers (modules/compat.lua, loaded first — see its header
-- for why these exist). Aliased here so call sites stay short.
-- NOTE: this chunk is close to Lua's hard limit of 200 file-level locals
-- (currently ~183). Prefer PVPHUB.Compat.X at the call site over adding new
-- aliases here until the file is split up — see the audit's F-09.
local GetSpecIndex      = PVPHUB.Compat.GetSpecIndex
local GetSpecInfo       = PVPHUB.Compat.GetSpecInfo
local GetItemCountSafe  = PVPHUB.Compat.GetItemCount

-- Shared named font object used as the template for ALL data rows and column
-- headers. Updating this one object instantly changes every FontString that
-- uses "PVPHUBDataFont" as its template — no UpdateContent rebuild needed for
-- font-family changes. Font size changes still need a rebuild for layout.
PVPHUB.dataFont = CreateFont("PVPHUBDataFont")
PVPHUB.dataFont:SetFont("Fonts\\FRIZQT__.TTF", 12, "OUTLINE")
PVPHUB.dataFont:SetShadowColor(0, 0, 0, 0.7)
PVPHUB.dataFont:SetShadowOffset(1, -1)

-- Resolve a font name from the DB to its file path.
-- Always reads PVPHUB_SETTINGS so there is one source of truth.
local PVPHUB_BUILTIN_FONTS = {
    ["Friz Quadrata TT"] = "Fonts\\FRIZQT__.TTF",
    ["Arial Narrow"]     = "Fonts\\ARIALN.TTF",
    ["Morpheus"]         = "Fonts\\MORPHEUS.TTF",
    ["Skurri"]           = "Fonts\\skurri.ttf",
}
local function PVPHUB_ResolveFontPath(name)
    name = name or (PVPHUB_SETTINGS and PVPHUB_SETTINGS.selectedFont) or "Friz Quadrata TT"
    -- 1. PVPHUB bundled fonts (guaranteed to exist once files are in media/fonts/)
    if PVPHUB.bundledFonts and PVPHUB.bundledFontBase then
        for _, entry in ipairs(PVPHUB.bundledFonts) do
            if entry[1] == name then return PVPHUB.bundledFontBase .. entry[2] end
        end
    end
    -- 2. LibSharedMedia — read the raw hash table directly rather than using
    --    LSM:Fetch.  LSM:Fetch honours any global override set by font-manager
    --    addons (e.g. Fontmancer) which would silently return the wrong font.
    --    LSM:HashTable bypasses that override and always returns the real path.
    if LibStub then
        local LSM = LibStub("LibSharedMedia-3.0", true)
        if LSM and LSM.HashTable then
            local fontTable = LSM:HashTable("font")
            if fontTable and fontTable[name] then return fontTable[name] end
        end
    end
    -- 3. WoW built-in fonts
    return PVPHUB_BUILTIN_FONTS[name]
        or PVPHUB_BUILTIN_FONTS[(PVPHUB_SETTINGS and PVPHUB_SETTINGS.selectedFont) or "Friz Quadrata TT"]
        or "Fonts\\FRIZQT__.TTF"
end

-- Safe SetFont: applies a font with graceful fallback.
-- Sets IsFontmancerPreview = true before each call so Fontmancer's global
-- metatable hook (hooksecurefunc on FontString.SetFont) skips this instance.
-- Because StoreOriginals is never called for skipped instances, Fontmancer's
-- UpdateAllStoredInstances also never touches these FontStrings.
local function SafeSetFont(fontString, path, size, flags)
    if not fontString then return end
    path = path or PVPHUB_ResolveFontPath()
    fontString.IsFontmancerPreview = true   -- exempt from Fontmancer's hook
    local ok, result = pcall(function() return fontString:SetFont(path, size or 12, flags or "OUTLINE") end)
    if not (ok and result) then
        fontString:SetFont("Fonts\\FRIZQT__.TTF", size or 12, flags or "OUTLINE")
    end
end

-- Global registry of every FontString that should track the Style section's
-- font selection: main window rows/headers, Settings/Stats tab chrome, hover
-- tooltips, the Queue Timer window — everything except Streamer Mode, which
-- keeps its own independent font setting (compactMode.selectedFont in
-- modules/compact.lua). Plain SetFont calls only apply once at creation, so
-- anything long-lived (pooled tooltip rows, settings labels built once when
-- a tab first opens) would otherwise keep whatever font was selected at the
-- time it was created. RegisterTrackedFont applies the current font
-- immediately and remembers the FontString so PVPHUB:RefreshTrackedFonts()
-- (called from ApplyFontChanges when the user picks a new font) can push the
-- change to it live.
--
-- Scopes: FontStrings belonging to UI that gets rebuilt (currently the Season
-- tab, which recreates every card and tile on each render) must be registered
-- under a scope name, and that scope cleared before the rebuild. Without it
-- this table only ever grew: it holds a hard reference to every FontString it
-- has ever seen, so orphaned ones could never be collected and
-- RefreshTrackedFonts got slower with every render. Long-lived chrome that is
-- built once needs no scope and stays in the default bucket forever.
PVPHUB._trackedFontStrings = PVPHUB._trackedFontStrings or {}
PVPHUB._trackedFontScopes  = PVPHUB._trackedFontScopes  or {}
local function RegisterTrackedFont(fontString, size, flags, scope)
    if not fontString then return fontString end
    size = size or 12
    flags = flags or "OUTLINE"
    local bucket = PVPHUB._trackedFontStrings
    if scope then
        bucket = PVPHUB._trackedFontScopes[scope]
        if not bucket then
            bucket = {}
            PVPHUB._trackedFontScopes[scope] = bucket
        end
    end
    -- Registering the same FontString again (e.g. the main window's footer
    -- note, re-registered on every UpdateContent) updates its entry instead of
    -- appending a duplicate, so the bucket can't grow with every refresh.
    -- A cleared scope gets a fresh bucket, which makes the old entry stale and
    -- lets the FontString register into the new one.
    local entry = fontString._pvphubTrackEntry
    if entry and fontString._pvphubTrackBucket == bucket then
        entry.size, entry.flags = size, flags
    else
        entry = { fs = fontString, size = size, flags = flags }
        fontString._pvphubTrackEntry = entry
        fontString._pvphubTrackBucket = bucket
        table.insert(bucket, entry)
    end
    SafeSetFont(fontString, PVPHUB_ResolveFontPath(), size, flags)
    return fontString
end

-- Drops every FontString registered under a scope. Call immediately before
-- rebuilding that scope's widgets.
local function ClearTrackedFontScope(scope)
    if scope and PVPHUB._trackedFontScopes[scope] then
        PVPHUB._trackedFontScopes[scope] = {}
    end
end
PVPHUB._RegisterTrackedFont = RegisterTrackedFont
PVPHUB._ClearTrackedFontScope = ClearTrackedFontScope
PVPHUB._ResolveFontPath = PVPHUB_ResolveFontPath
PVPHUB._SafeSetFont = SafeSetFont

function PVPHUB:RefreshTrackedFonts()
    local path = PVPHUB_ResolveFontPath()
    for _, entry in ipairs(PVPHUB._trackedFontStrings) do
        if entry.fs then
            SafeSetFont(entry.fs, path, entry.size, entry.flags)
        end
    end
    for _, bucket in pairs(PVPHUB._trackedFontScopes) do
        for _, entry in ipairs(bucket) do
            if entry.fs then
                SafeSetFont(entry.fs, path, entry.size, entry.flags)
            end
        end
    end
end

-- Eased mouse-wheel scrolling for any ScrollFrame: each wheel notch moves a
-- target, and the frame glides there over a few frames instead of jumping a
-- fixed step. Spinning the wheel quickly keeps adding to the same target, so
-- long lists can still be crossed fast. Replaces whatever OnMouseWheel the
-- frame had (template default or custom). A field rather than a local: the
-- main chunk of this file is at Lua's 200-local limit.
function PVPHUB.EnableSmoothScroll(scrollFrame, step)
    step = step or 40
    local target
    local driver = scrollFrame._pvphubScrollDriver
    if not driver then
        -- Child of the scroll frame, so it stops when the frame is hidden.
        driver = CreateFrame("Frame", nil, scrollFrame)
        scrollFrame._pvphubScrollDriver = driver
    end
    driver:Hide()
    driver:SetScript("OnUpdate", function(self, elapsed)
        local current = scrollFrame:GetVerticalScroll()
        local goal = math.max(0, math.min(target or current, scrollFrame:GetVerticalScrollRange()))
        local diff = goal - current
        if math.abs(diff) < 0.5 then
            scrollFrame:SetVerticalScroll(goal)
            self:Hide()
            return
        end
        scrollFrame:SetVerticalScroll(current + diff * math.min(1, elapsed * 14))
    end)
    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(self, delta)
        local maxScroll = self:GetVerticalScrollRange()
        if maxScroll <= 0 then return end
        -- Continue from where a running glide is heading so notches add up.
        local base = (driver:IsShown() and target) or self:GetVerticalScroll()
        target = math.max(0, math.min(base - delta * step, maxScroll))
        driver:Show()
    end)
end

-- Opens Blizzard's current menu system (MenuUtil) from one of our styled
-- dropdown shells (UIDropDownMenuTemplate + ApplyModernDropdownStyling)
-- instead of the legacy UIDropDownMenu list. Those legacy lists are shared
-- global frames (DropDownList1, 2, ...) that every addon writes into, which
-- is how taint from one addon spreads to other addons' and Blizzard's menus.
-- The shell keeps its look and text; only what opens on click changes.
-- generator(ownerRegion, rootDescription) builds the menu each time it opens.
function PVPHUB.AttachModernMenu(dropdown, generator)
    local btn = dropdown and (dropdown.Button or _G[(dropdown:GetName() or "") .. "Button"])
    if not btn or not MenuUtil then return end
    -- The template opens its legacy list from OnMouseDown
    btn:SetScript("OnMouseDown", nil)
    btn:SetScript("OnClick", function()
        MenuUtil.CreateContextMenu(dropdown, generator)
    end)
end

-- Menu entry text with an optional icon in front (file ID or path).
function PVPHUB.MenuText(text, icon)
    if not icon then return text end
    return "|T" .. icon .. ":14:14|t " .. text
end

-- Scrollable font picker used in both main-window settings panels.
-- Uses UIDropDownMenuTemplate + ApplyModernDropdownStyling for the button so it
-- looks identical to the Theme/Sort dropdowns, but replaces the click handler
-- with a custom scrollable popup instead of WoW's built-in dropdown list.
-- Returns the wrapper frame (for anchoring the next element below it).
local _fontPickerSeq = 0
function PVPHUB_CreateFontPicker(parent, anchorTo, anchorPoint, xOff, yOff, maxHeight, getSelected, onSelect, getFontList)
    _fontPickerSeq = _fontPickerSeq + 1
    local frameName = "PVPHUBFontPicker" .. _fontPickerSeq
    local rowH  = 22
    local width = 200
    local items = getFontList()

    -- UIDropDownMenuTemplate gives us the exact same visual shell as Theme/Sort.
    local wrapper = CreateFrame("Frame", frameName, parent, "UIDropDownMenuTemplate")
    wrapper:SetPoint("TOPLEFT", anchorTo, anchorPoint, xOff, yOff)
    UIDropDownMenu_SetWidth(wrapper, width - 32)
    UIDropDownMenu_SetText(wrapper, getSelected())
    -- ApplyModernDropdownStyling is a local defined later in this file; callers
    -- must apply it themselves after PVPHUB_CreateFontPicker returns.

    -- Hijack the toggle button so it opens our scrollable popup instead.
    local toggleBtn = wrapper.Button or _G[frameName .. "Button"]

    -- Click-catcher
    local catcher = CreateFrame("Frame", nil, UIParent)
    catcher:SetAllPoints(UIParent); catcher:EnableMouse(true)
    catcher:SetFrameStrata("FULLSCREEN_DIALOG"); catcher:SetFrameLevel(199); catcher:Hide()

    -- Popup
    local totalH = #items * rowH
    local popupH = maxHeight and math.min(totalH, maxHeight) or totalH
    local popup  = CreateFrame("Frame", nil, UIParent)
    popup:SetSize(width, popupH)
    popup:SetFrameStrata("FULLSCREEN_DIALOG"); popup:SetFrameLevel(200)
    popup:SetPoint("TOPLEFT", wrapper, "BOTTOMLEFT", 22, -2); popup:Hide()
    local popBg = popup:CreateTexture(nil, "BACKGROUND"); popBg:SetAllPoints()
    popBg:SetColorTexture(0.08, 0.08, 0.12, 0.97)
    local popBorderT = popup:CreateTexture(nil, "BORDER"); popBorderT:SetAllPoints()
    popBorderT:SetColorTexture(0.30, 0.30, 0.40, 0.8)
    local popInner = popup:CreateTexture(nil, "ARTWORK"); popInner:SetAllPoints()
    popInner:SetColorTexture(0.08, 0.08, 0.12, 0.97)
    popInner:SetPoint("TOPLEFT", 1, -1); popInner:SetPoint("BOTTOMRIGHT", -1, 1)

    -- Scroll support
    local rowParent
    if maxHeight and totalH > maxHeight then
        local sf = CreateFrame("ScrollFrame", nil, popup)
        sf:SetPoint("TOPLEFT", 1, -1); sf:SetPoint("BOTTOMRIGHT", -1, 1)
        sf:EnableMouseWheel(true)
        local sc = CreateFrame("Frame", nil, sf)
        sc:SetSize(width - 2, totalH)
        sf:SetScrollChild(sc)
        PVPHUB.EnableSmoothScroll(sf, rowH * 3)
        rowParent = sc

        -- Gradient + arrow indicators on the popup (OVERLAY so they render above rows)
        local BG = {0.08, 0.08, 0.12}

        local fadeTop = popup:CreateTexture(nil, "OVERLAY")
        fadeTop:SetPoint("TOPLEFT",  popup, "TOPLEFT",  1, -1)
        fadeTop:SetPoint("TOPRIGHT", popup, "TOPRIGHT", -1, -1)
        fadeTop:SetHeight(28)
        fadeTop:SetTexture("Interface\\Buttons\\WHITE8x8")
        fadeTop:SetGradient("VERTICAL",
            CreateColor(BG[1], BG[2], BG[3], 0.92),
            CreateColor(BG[1], BG[2], BG[3], 0))
        fadeTop:Hide()

        -- Atlas texture rotated 180° = up arrow (same atlas the dropdown button uses)
        local arrowTop = popup:CreateTexture(nil, "OVERLAY")
        arrowTop:SetSize(10, 10)
        arrowTop:SetAtlas("auctionhouse-ui-sortarrow")
        arrowTop:SetRotation(math.pi)
        arrowTop:SetPoint("TOPRIGHT", popup, "TOPRIGHT", -6, -6)
        arrowTop:SetVertexColor(0.55, 0.70, 1.0, 0.90)
        arrowTop:Hide()

        local fadeBot = popup:CreateTexture(nil, "OVERLAY")
        fadeBot:SetPoint("BOTTOMLEFT",  popup, "BOTTOMLEFT",  1, 1)
        fadeBot:SetPoint("BOTTOMRIGHT", popup, "BOTTOMRIGHT", -1, 1)
        fadeBot:SetHeight(28)
        fadeBot:SetTexture("Interface\\Buttons\\WHITE8x8")
        fadeBot:SetGradient("VERTICAL",
            CreateColor(BG[1], BG[2], BG[3], 0),
            CreateColor(BG[1], BG[2], BG[3], 0.92))

        local arrowBot = popup:CreateTexture(nil, "OVERLAY")
        arrowBot:SetSize(10, 10)
        arrowBot:SetAtlas("auctionhouse-ui-sortarrow")
        arrowBot:SetPoint("BOTTOMRIGHT", popup, "BOTTOMRIGHT", -6, 6)
        arrowBot:SetVertexColor(0.55, 0.70, 1.0, 0.90)

        local function updateIndicators()
            local cur = sf:GetVerticalScroll()
            local max = sf:GetVerticalScrollRange()
            fadeTop:SetShown(cur > 1)
            arrowTop:SetShown(cur > 1)
            fadeBot:SetShown(cur < max - 1)
            arrowBot:SetShown(cur < max - 1)
        end
        sf:SetScript("OnVerticalScroll", function() updateIndicators() end)
        -- Store so the merged OnShow below can call it
        popup._updateIndicators = updateIndicators
        popup._scrollFrame      = sf
    else
        rowParent = popup
    end

    -- Hover preview panel
    local previewFrame = CreateFrame("Frame", nil, UIParent)
    previewFrame:SetSize(220, 52)
    previewFrame:SetFrameStrata("FULLSCREEN_DIALOG")
    previewFrame:SetFrameLevel(202)
    previewFrame:Hide()
    local pvBg = previewFrame:CreateTexture(nil, "BACKGROUND")
    pvBg:SetAllPoints(); pvBg:SetColorTexture(0.05, 0.03, 0.10, 0.95)
    local pvBorder = previewFrame:CreateTexture(nil, "BORDER")
    pvBorder:SetPoint("TOPLEFT", -1, 1); pvBorder:SetPoint("BOTTOMRIGHT", 1, -1)
    pvBorder:SetColorTexture(0.4, 0.2, 0.6, 1)
    local pvLabel = previewFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    pvLabel:SetPoint("TOP", previewFrame, "TOP", 0, -6)
    pvLabel:SetTextColor(0.6, 0.6, 0.6); pvLabel:SetText("Preview")
    local pvText = previewFrame:CreateFontString(nil, "OVERLAY")
    pvText:SetPoint("CENTER", previewFrame, "CENTER", 0, -5)
    SafeSetFont(pvText, PVPHUB_ResolveFontPath(), 18, "")
    pvText:SetTextColor(1, 1, 1); pvText:SetText("AaBbCc 123")

    -- Rows
    local rows = {}
    for i, name in ipairs(items) do
        local row = CreateFrame("Button", nil, rowParent)
        row:SetSize(width, rowH)
        row:SetPoint("TOPLEFT", rowParent, "TOPLEFT", 0, -(i - 1) * rowH)
        local rbg = row:CreateTexture(nil, "BACKGROUND"); rbg:SetAllPoints()
        rbg:SetColorTexture(0, 0, 0, 0)
        local rhl = row:CreateTexture(nil, "HIGHLIGHT"); rhl:SetAllPoints()
        rhl:SetColorTexture(0.20, 0.60, 1.0, 0.13)
        local rtxt = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        rtxt:SetPoint("LEFT", row, "LEFT", 8, 0); rtxt:SetJustifyH("LEFT")
        rtxt:SetText(name)
        -- render the font name in its own typeface
        SafeSetFont(rtxt, PVPHUB_ResolveFontPath(name), 12, "")
        row.fontName = name; row.rbg = rbg
        row:SetScript("OnClick", function()
            UIDropDownMenu_SetText(wrapper, name)
            for _, r in ipairs(rows) do r.rbg:SetColorTexture(0, 0, 0, 0) end
            rbg:SetColorTexture(0.20, 0.60, 1.0, 0.18)
            popup:Hide(); catcher:Hide()
            onSelect(name)
        end)
        row:SetScript("OnEnter", function()
            SafeSetFont(pvText, PVPHUB_ResolveFontPath(name), 18, "")
            previewFrame:ClearAllPoints()
            previewFrame:SetPoint("LEFT", popup, "RIGHT", 6, 0)
            previewFrame:Show()
        end)
        row:SetScript("OnLeave", function() previewFrame:Hide() end)
        rows[i] = row
    end

    local function refreshHighlight()
        local cur = getSelected()
        for _, r in ipairs(rows) do
            r.rbg:SetColorTexture(r.fontName == cur and 0.20 or 0, r.fontName == cur and 0.60 or 0, r.fontName == cur and 1.0 or 0, r.fontName == cur and 0.18 or 0)
        end
    end

    catcher:SetScript("OnMouseDown", function() popup:Hide(); catcher:Hide() end)
    popup:SetScript("OnShow", function()
        refreshHighlight()
        catcher:Show()
        if popup._scrollFrame then
            local cur = getSelected()
            local selIdx = 0
            for i, item in ipairs(items) do if item == cur then selIdx = i break end end
            local sf = popup._scrollFrame
            local centred = (selIdx - 1) * rowH - (popupH / 2) + (rowH / 2)
            sf:SetVerticalScroll(math.max(0, math.min(centred, sf:GetVerticalScrollRange())))
        end
        if popup._updateIndicators then popup._updateIndicators() end
    end)
    popup:SetScript("OnHide", function() catcher:Hide(); previewFrame:Hide() end)
    -- The list is a frame of its own (UIParent): it closes with the dropdown,
    -- e.g. when Escape closes the window while the list is open
    wrapper:HookScript("OnHide", function() popup:Hide() end)

    if toggleBtn then
        -- The template opens its legacy dropdown list from OnMouseDown; this
        -- picker shows its own popup instead.
        toggleBtn:SetScript("OnMouseDown", nil)
        toggleBtn:SetScript("OnClick", function()
            if popup:IsShown() then popup:Hide() else UIDropDownMenu_SetText(wrapper, getSelected()); popup:Show() end
        end)
    end

    return wrapper
end

-- Helper to ensure compactMode settings are always initialized
function PVPHUB:EnsureCompactModeDefaults()
    PVPHUB_SETTINGS.compactMode = PVPHUB_SETTINGS.compactMode or {}
    local cm = PVPHUB_SETTINGS.compactMode
    if cm.hideBackground == nil then cm.hideBackground = false end
    if cm.hideInPvP == nil then cm.hideInPvP = false end
    if cm.hideServerNames == nil then cm.hideServerNames = false end
    if cm.locked == nil then cm.locked = false end   -- the overlay can't be dragged
    if cm.selectedFont == nil then cm.selectedFont = "Friz Quadrata TT" end
    if cm.backgroundColor == nil then cm.backgroundColor = {0.1, 0.1, 0.1, 0.8} end -- Default dark background
    if cm.showRatings == nil then
        cm.showRatings = { rating2v2 = true, rating3v3 = true, ratingShuffle = true, ratingBlitz = true, ratingRBG = false }
    end
    if cm.showRatings.ratingRBG == nil then
        cm.showRatings.ratingRBG = false
    end
    if cm.selectedChars == nil then cm.selectedChars = {} end
    -- pinnedSpecs[charKey] = { [specID] = true, ... } — which specs to show as
    -- their own row (each across every enabled bracket column). selectedChars
    -- only applies to characters with no rated spec yet (shown as one combined
    -- row that just follows whichever spec is currently active); once a
    -- character has earned a rating in any spec, it "graduates" to being
    -- controlled entirely through pinnedSpecs instead, so its rating keeps
    -- showing no matter what spec is currently active — see
    -- PromoteToMultiSpecIfNeeded in compact.lua.
    if cm.pinnedSpecs == nil then cm.pinnedSpecs = {} end
    -- promotedMultiSpec[charKey] = true once a character has graduated, so the
    -- one-time hand-off from selectedChars to pinnedSpecs never re-fires (e.g.
    -- after the user manually unticks every pin, leaving it at zero rows).
    if cm.promotedMultiSpec == nil then cm.promotedMultiSpec = {} end
end

-- Debug mode flag (can be enabled by users for troubleshooting)
local PVPHUB_DEBUG = false

-- Helper function for debug/warning messages
local function DebugPrint(message, forceShow)
    if PVPHUB_DEBUG or forceShow then
        print("|cffff0000[PVPHUB]|r " .. message)
    end
end

-- Helper function for PVPHUB print messages that respects user settings
local function PVPHubPrint(message)
    if not PVPHUB_SETTINGS.disablePrintMessages then
        print(message)
    end
end

-- Helper function to format timestamps into actual date/time
local function FormatTimestamp(timestamp)
    if not timestamp then return "" end
    
    local dateTable = date("*t", timestamp)
    
    -- Get user preference (EU or US)
    local dateFormat = PVPHUB_SETTINGS.dateFormat or "EU"
    
    if dateFormat == "US" then
        -- US format: MM.DD.YY
        return string.format("%02d.%02d.%02d", 
            dateTable.month,
            dateTable.day,
            dateTable.year % 100)
    else
        -- EU format: DD.MM.YY (default)
        return string.format("%02d.%02d.%02d", 
            dateTable.day,
            dateTable.month,
            dateTable.year % 100)
    end
end

-- Cheap, order-independent fingerprint of everything the character windows
-- display. Data-driven refreshes compare it with the fingerprint each window
-- was last built from and skip the rebuild when nothing changed. Both windows
-- rebuild their widgets on every refresh, and most refresh triggers (bag,
-- currency and money events, the follow-up rating pass half a second later)
-- arrive with identical data — skipping those is what keeps a long session
-- from piling up widgets.
--
-- Fields that change on every write without changing what is shown
-- (timestamps) are left out. Arrays such as match history only contribute
-- their length and newest entry: an appended match changes both.
--
-- NOTE: this file is at Lua's limit of 200 active local variables in the main
-- chunk. Helpers here live inside a do-block so only PVPHUB_RefreshUI (which
-- existed before) stays a file-level local; adding any new file-level local
-- elsewhere will stop the whole addon from loading.
local PVPHUB_RefreshUI
do
    local SIGNATURE_SKIP_KEYS = {
        lastSeen = true, lastUpdate = true, lastUpdated = true,
        timestamp = true, preMatchSnap = true,
    }

    local function KeyWeight(k)
        if type(k) == "number" then return k % 97 + 1 end
        k = tostring(k)
        return #k * 7 + (string.byte(k, 1) or 0) + (string.byte(k, -1) or 0)
    end

    local function SignatureOf(v, depth)
        local t = type(v)
        if t == "number" then return v end
        if t == "string" then return #v * 31 + (string.byte(v, 1) or 0) end
        if t == "boolean" then return v and 7 or 3 end
        if t ~= "table" or depth > 4 then return 0 end
        local n = #v
        if n > 0 then
            return n * 1009 + SignatureOf(v[n], depth + 1)
        end
        local sum = 0
        for k, sv in pairs(v) do
            if not SIGNATURE_SKIP_KEYS[k] then
                sum = sum + SignatureOf(sv, depth + 1) * KeyWeight(k)
            end
        end
        return sum
    end

    local function ComputeDisplaySignature()
        local ok, sig = pcall(function()
            local seasonStart = (PVPHUB_SETTINGS and PVPHUB_SETTINGS.seasonStartTimestamp) or 0
            local sum, chars = 0, 0
            if type(PVPHUB_DB) == "table" then
                for charKey, data in pairs(PVPHUB_DB) do
                    if type(data) == "table" then
                        chars = chars + 1
                        sum = sum + SignatureOf(data, 1) * KeyWeight(charKey)
                        -- lastSeen itself is skipped above; only crossing the
                        -- season boundary changes what is shown (the stale tag).
                        if (data.lastSeen or 0) >= seasonStart then
                            sum = sum + KeyWeight(charKey)
                        end
                    end
                end
            end
            if PVPHUB_SETTINGS then
                sum = sum + (PVPHUB_SETTINGS.warbandGold or 0) * 3
                          + seasonStart * 5
                          + (PVPHUB_SETTINGS.lastKnownSeasonID or 0) * 11
            end
            local season = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
            return sum + chars * 104729 + season * 13
        end)
        -- On failure return a value that never matches, so the window rebuilds.
        if ok then return sig end
        return GetTime()
    end
    PVPHUB._ComputeDisplaySignature = ComputeDisplaySignature

    local function RefreshVisibleWindowsNow()
        local sig = ComputeDisplaySignature()
        if PVPHUB.window and PVPHUB.window:IsShown() and PVPHUB.window.UpdateContent
           and sig ~= PVPHUB._mainRenderSig then
            local columnGhost, groupGhost = PVPHUB._columnDragGhost, PVPHUB._groupDragGhost
            if (PVPHUB._draggingColumnKey and columnGhost and columnGhost:IsVisible())
               or (PVPHUB._draggingGroupIndex and groupGhost and groupGhost:IsVisible()) then
                -- A rebuild would pull the headers out from under an
                -- in-progress column or group drag; try again once it's dropped.
                PVPHUB_RefreshUI()
            else
                PVPHUB.window:UpdateContent()
            end
        end
        if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() and PVPHUB.UpdateCompactWindow
           and sig ~= PVPHUB._compactRenderSig then
            PVPHUB:UpdateCompactWindow()
        end
    end

    -- Refreshes both main and compact windows if they exist and are currently
    -- visible. Requests are coalesced: a burst of events (an honor gain fires a
    -- chat event, a currency event and a full data update within a second)
    -- produces one refresh, and hidden windows are left alone — they rebuild
    -- when they are next shown.
    local REFRESH_DELAY = 0.25
    local refreshQueued = false
    PVPHUB_RefreshUI = function()
        if refreshQueued then return end
        refreshQueued = true
        C_Timer.After(REFRESH_DELAY, function()
            refreshQueued = false
            RefreshVisibleWindowsNow()
        end)
    end
end

-- Detect whether the player is inside a PvP instance (battleground or arena),
-- including the preparation phase before the match starts — hiding during prep
-- is intentional.  Mirrors Blizzard's instance type conventions:
--   instanceType == "pvp"   — battleground (fires on zone-in, covers prep)
--   instanceType == "arena" — arena (fires on zone-in, covers prep)
-- C_PvP.IsMatchActive() is kept as a secondary safety net for the narrow window
-- during loading screen transitions where IsInInstance() may not have updated yet.
local function IsInActivePvP()
    -- Primary: instance type is set the moment the player zones in, so this
    -- correctly catches both the preparation phase and the active match.
    local inInstance, instanceType = IsInInstance()
    if inInstance and (instanceType == "pvp" or instanceType == "arena") then
        return true
    end

    -- Secondary safety net: catches active matches during loading transitions
    -- where IsInInstance() hasn't updated yet.
    if C_PvP.IsMatchActive and C_PvP.IsMatchActive() then
        return true
    end

    return false
end


-- Constants and Configuration

-- Currency IDs for automatic cap detection and color coding
-- When Blizzard introduces seasonal caps (like on August 12th), these currencies
-- will automatically detect their new caps and apply the same color progression as Honor
local CURRENCY_IDS = {
    honor = 1792,
    conquest = 1602,
    bloodytokens = 2123, -- Bloody Tokens currency ID
}



local BLOODSTONE_ITEM_ID = 253307  -- Updated for Midnight expansion (Infused Heliotrope)

-- Class icon paths for row rendering (circular class badge icons)
local CLASS_ICON_PATHS = {
    DEATHKNIGHT = "Interface\\Icons\\ClassIcon_DeathKnight",
    DEMONHUNTER = "Interface\\Icons\\ClassIcon_DemonHunter",
    DRUID       = "Interface\\Icons\\ClassIcon_Druid",
    EVOKER      = "Interface\\Icons\\ClassIcon_Evoker",
    HUNTER      = "Interface\\Icons\\ClassIcon_Hunter",
    MAGE        = "Interface\\Icons\\ClassIcon_Mage",
    MONK        = "Interface\\Icons\\ClassIcon_Monk",
    PALADIN     = "Interface\\Icons\\ClassIcon_Paladin",
    PRIEST      = "Interface\\Icons\\ClassIcon_Priest",
    ROGUE       = "Interface\\Icons\\ClassIcon_Rogue",
    SHAMAN      = "Interface\\Icons\\ClassIcon_Shaman",
    WARLOCK     = "Interface\\Icons\\ClassIcon_Warlock",
    WARRIOR     = "Interface\\Icons\\ClassIcon_Warrior",
}

-- Color themes for the UI
local COLOR_THEMES = {
    BLUE = {
        WINDOW_BG = {0.05, 0.08, 0.12, 0.95},
        WINDOW_BORDER = {0.2, 0.3, 0.5, 1},
        WINDOW_GLOW = {0.1, 0.2, 0.4, 0.3},
        TITLE_COLOR = {0.4, 0.6, 1, 1},
        SCALE_BUTTON_BG = {0.2, 0.3, 0.5, 0.8},
        SCALE_BUTTON_SELECTED = {0.4, 0.6, 1, 1},
        SCALE_BUTTON_HOVER = {0.3, 0.4, 0.7, 1},
        HEADER_COLOR = {1, 0.85, 0.9, 1},
        SUMMARY_TEXT = {1, 0.8, 0.9, 0.9},
        CURRENT_CHAR_BG = {0.2, 0.4, 0.6, 0.12},
        CURRENT_CHAR_BORDER = {0.4, 0.6, 0.8, 0.6},
        SELECTED_CHAR_BG = {0.2, 0.4, 1, 0.15},
        ALTERNATING_ROW_BG = {0.15, 0.2, 0.3, 0.35},
        HOVER_BG = {1, 1, 1, 0.12},
        COMPACT_BG = {0.05, 0.08, 0.12, 0.3},
        COMPACT_BORDER = {0.2, 0.3, 0.5, 0.4},
        SETTINGS_BG = {0.1, 0.12, 0.15, 0.95},
        SETTINGS_BORDER = {0.3, 0.35, 0.4, 1},
        ACCENT_LINE = {0.4, 0.6, 1, 0.6},
        HEADER_LINE = {0.3, 0.5, 0.8, 0.5},
        SUMMARY_LINE = {0.2, 0.4, 0.7, 0.4},
        TAB_ACTIVE_BG = {0.2, 0.3, 0.5, 0.9},
        TAB_ACTIVE_BORDER = {1, 0.9, 0.4, 1}, -- Light yellow for active tab
        TAB_INACTIVE_BG = {0.1, 0.15, 0.25, 0.85},
        TAB_INACTIVE_BORDER = {0.2, 0.3, 0.5, 0.8},
        TAB_HOVER_BG = {0.15, 0.25, 0.4, 0.8}
    },
    RED = {
        WINDOW_BG = {0.08, 0.05, 0.05, 0.95},
        WINDOW_BORDER = {0.35, 0.2, 0.25, 1},
        WINDOW_GLOW = {0.4, 0.1, 0.2, 0.3},
        TITLE_COLOR = {1, 0.29, 0.29, 1},
        SCALE_BUTTON_BG = {0.35, 0.2, 0.25, 0.8},
        SCALE_BUTTON_SELECTED = {1, 0.4, 0.6, 1},
        SCALE_BUTTON_HOVER = {0.6, 0.3, 0.4, 1},
        HEADER_COLOR = {1, 0.85, 0.9, 1},
        SUMMARY_TEXT = {1, 0.8, 0.9, 0.9},
        CURRENT_CHAR_BG = {0.4, 0.2, 0.2, 0.12},
        CURRENT_CHAR_BORDER = {0.7, 0.4, 0.4, 0.6},
        SELECTED_CHAR_BG = {1, 0.2, 0.4, 0.15},
        ALTERNATING_ROW_BG = {0.3, 0.15, 0.15, 0.35},
        HOVER_BG = {1, 1, 1, 0.12},
        COMPACT_BG = {0.08, 0.05, 0.05, 0.3},
        COMPACT_BORDER = {0.35, 0.2, 0.25, 0.4},
        SETTINGS_BG = {0.12, 0.1, 0.1, 0.95},
        SETTINGS_BORDER = {0.35, 0.3, 0.3, 1},
        ACCENT_LINE = {0.8, 0.3, 0.5, 0.6},
        HEADER_LINE = {0.5, 0.2, 0.3, 0.5},
        SUMMARY_LINE = {0.6, 0.2, 0.3, 0.4},
        TAB_ACTIVE_BG = {0.35, 0.2, 0.25, 0.9},
        TAB_ACTIVE_BORDER = {1, 0.9, 0.4, 1}, -- Light yellow for active tab
        TAB_INACTIVE_BG = {0.2, 0.1, 0.15, 0.85},
        TAB_INACTIVE_BORDER = {0.35, 0.2, 0.25, 0.8},
        TAB_HOVER_BG = {0.3, 0.15, 0.2, 0.8}
    },
    DARK = {
        WINDOW_BG = {0.02, 0.02, 0.02, 0.95},
        WINDOW_BORDER = {0.15, 0.15, 0.15, 1},
        WINDOW_GLOW = {0.1, 0.1, 0.1, 0.3},
        TITLE_COLOR = {0.9, 0.9, 0.9, 1},
        SCALE_BUTTON_BG = {0.15, 0.15, 0.15, 0.8},
        SCALE_BUTTON_SELECTED = {0.4, 0.4, 0.4, 1},
        SCALE_BUTTON_HOVER = {0.25, 0.25, 0.25, 1},
        HEADER_COLOR = {0.8, 0.8, 0.8, 1},
        SUMMARY_TEXT = {0.7, 0.7, 0.7, 0.9},
        CURRENT_CHAR_BG = {0.35, 0.35, 0.35, 0.25},
        CURRENT_CHAR_BORDER = {0.6, 0.6, 0.6, 0.8},
        SELECTED_CHAR_BG = {0.3, 0.3, 0.3, 0.15},
        ALTERNATING_ROW_BG = {0.18, 0.18, 0.18, 0.4},
        HOVER_BG = {1, 1, 1, 0.12},
        COMPACT_BG = {0.02, 0.02, 0.02, 0.3},
        COMPACT_BORDER = {0.15, 0.15, 0.15, 0.4},
        SETTINGS_BG = {0.05, 0.05, 0.05, 0.95},
        SETTINGS_BORDER = {0.2, 0.2, 0.2, 1},
        ACCENT_LINE = {0.4, 0.4, 0.4, 0.6},
        HEADER_LINE = {0.3, 0.3, 0.3, 0.5},
        SUMMARY_LINE = {0.25, 0.25, 0.25, 0.4},
        TAB_ACTIVE_BG = {0.3, 0.3, 0.3, 0.9},
        TAB_ACTIVE_BORDER = {1, 0.9, 0.4, 1}, -- Light yellow for active tab
        TAB_INACTIVE_BG = {0.1, 0.1, 0.1, 0.85},
        TAB_INACTIVE_BORDER = {0.25, 0.25, 0.25, 0.8},
        TAB_HOVER_BG = {0.2, 0.2, 0.2, 0.8}
    },
    MIDNIGHT = {
        WINDOW_BG = {0.05, 0.02, 0.12, 0.95},
        WINDOW_BORDER = {0.3, 0.15, 0.4, 1},
        WINDOW_GLOW = {0.4, 0.2, 0.6, 0.3},
        TITLE_COLOR = {0.8, 0.6, 1, 1},
        SCALE_BUTTON_BG = {0.2, 0.1, 0.3, 0.8},
        SCALE_BUTTON_SELECTED = {0.6, 0.4, 0.8, 1},
        SCALE_BUTTON_HOVER = {0.4, 0.25, 0.5, 1},
        HEADER_COLOR = {0.9, 0.8, 1, 1},
        SUMMARY_TEXT = {0.8, 0.7, 0.9, 0.9},
        CURRENT_CHAR_BG = {0.3, 0.15, 0.4, 0.12},
        CURRENT_CHAR_BORDER = {0.6, 0.4, 0.8, 0.6},
        SELECTED_CHAR_BG = {0.4, 0.2, 0.6, 0.15},
        ALTERNATING_ROW_BG = {0.2, 0.12, 0.25, 0.35},
        HOVER_BG = {1, 1, 1, 0.12},
        COMPACT_BG = {0.05, 0.02, 0.12, 0.3},
        COMPACT_BORDER = {0.3, 0.15, 0.4, 0.4},
        SETTINGS_BG = {0.08, 0.03, 0.15, 0.95},
        SETTINGS_BORDER = {0.35, 0.2, 0.45, 1},
        ACCENT_LINE = {0.7, 0.4, 0.9, 0.6},
        HEADER_LINE = {0.5, 0.3, 0.7, 0.5},
        SUMMARY_LINE = {0.4, 0.2, 0.6, 0.4},
        TAB_ACTIVE_BG = {0.3, 0.15, 0.4, 0.9},
        TAB_ACTIVE_BORDER = {1, 0.9, 0.4, 1}, -- Light yellow for active tab
        TAB_INACTIVE_BG = {0.15, 0.08, 0.2, 0.85},
        TAB_INACTIVE_BORDER = {0.3, 0.15, 0.4, 0.8},
        TAB_HOVER_BG = {0.25, 0.12, 0.3, 0.8}
    },
    AURORA = {
        -- Dark glass + indigo/violet accent, inspired by pvp.cx's UI.
        -- WINDOW_BG_TOP gives the window a top-to-bottom gradient (lighter
        -- indigo fading into near-black) instead of a flat fill.
        WINDOW_BG = {0.035, 0.035, 0.06, 0.95},
        WINDOW_BG_TOP = {0.16, 0.13, 0.32, 0.95},
        WINDOW_BORDER = {0.3, 0.28, 0.55, 1},
        WINDOW_GLOW = {0.45, 0.35, 0.95, 0.3},
        TITLE_COLOR = {0.64, 0.56, 1, 1},
        SCALE_BUTTON_BG = {0.2, 0.18, 0.42, 0.8},
        SCALE_BUTTON_SELECTED = {0.42, 0.38, 0.98, 1},
        SCALE_BUTTON_HOVER = {0.32, 0.28, 0.68, 1},
        HEADER_COLOR = {0.75, 0.76, 0.88, 1},
        SUMMARY_TEXT = {0.68, 0.7, 0.85, 0.9},
        CURRENT_CHAR_BG = {0.35, 0.32, 0.85, 0.12},
        CURRENT_CHAR_BORDER = {0.5, 0.45, 0.95, 0.6},
        SELECTED_CHAR_BG = {0.4, 0.35, 0.95, 0.15},
        ALTERNATING_ROW_BG = {0.1, 0.1, 0.16, 0.35},
        HOVER_BG = {1, 1, 1, 0.08},
        COMPACT_BG = {0.035, 0.035, 0.06, 0.3},
        COMPACT_BORDER = {0.3, 0.28, 0.55, 0.4},
        SETTINGS_BG = {0.06, 0.06, 0.1, 0.95},
        SETTINGS_BORDER = {0.32, 0.3, 0.58, 1},
        ACCENT_LINE = {0.45, 0.4, 0.98, 0.6},
        HEADER_LINE = {0.4, 0.36, 0.85, 0.5},
        SUMMARY_LINE = {0.32, 0.28, 0.68, 0.4},
        TAB_ACTIVE_BG = {0.3, 0.27, 0.72, 0.9},
        TAB_ACTIVE_BORDER = {0.55, 0.5, 1, 1},
        TAB_INACTIVE_BG = {0.12, 0.12, 0.18, 0.85},
        TAB_INACTIVE_BORDER = {0.25, 0.24, 0.4, 0.8},
        TAB_HOVER_BG = {0.2, 0.19, 0.38, 0.8}
    },
    GRAPHITE = {
        -- Opaque anthracite with a silver accent (7.0): quiet, so class and
        -- rating colors stand out. CARDS restyles the card view to match
        -- (neutral cards, silver instead of gold; see CardStyle in
        -- modules/cards.lua for the fields).
        WINDOW_BG = {0.085, 0.09, 0.1, 0.95},
        WINDOW_BORDER = {0.36, 0.37, 0.41, 1},
        WINDOW_GLOW = {0.25, 0.26, 0.3, 0.3},
        TITLE_COLOR = {0.95, 0.95, 0.96, 1},
        SCALE_BUTTON_BG = {0.2, 0.21, 0.23, 0.8},
        SCALE_BUTTON_SELECTED = {0.85, 0.86, 0.88, 1},
        SCALE_BUTTON_HOVER = {0.32, 0.33, 0.36, 1},
        HEADER_COLOR = {0.82, 0.83, 0.85, 1},
        SUMMARY_TEXT = {0.75, 0.76, 0.79, 0.9},
        CURRENT_CHAR_BG = {0.5, 0.51, 0.55, 0.14},
        CURRENT_CHAR_BORDER = {0.7, 0.71, 0.75, 0.6},
        SELECTED_CHAR_BG = {0.6, 0.61, 0.65, 0.16},
        ALTERNATING_ROW_BG = {0.13, 0.135, 0.15, 0.4},
        HOVER_BG = {1, 1, 1, 0.08},
        COMPACT_BG = {0.085, 0.09, 0.1, 0.3},
        COMPACT_BORDER = {0.36, 0.37, 0.41, 0.4},
        SETTINGS_BG = {0.1, 0.105, 0.115, 0.95},
        SETTINGS_BORDER = {0.26, 0.27, 0.3, 1},
        ACCENT_LINE = {0.78, 0.79, 0.82, 0.5},
        HEADER_LINE = {0.5, 0.51, 0.55, 0.45},
        SUMMARY_LINE = {0.4, 0.41, 0.45, 0.4},
        TAB_ACTIVE_BG = {0.2, 0.21, 0.23, 0.9},
        TAB_ACTIVE_BORDER = {0.85, 0.86, 0.88, 1},
        TAB_INACTIVE_BG = {0.11, 0.115, 0.125, 0.85},
        TAB_INACTIVE_BORDER = {0.24, 0.25, 0.28, 0.8},
        TAB_HOVER_BG = {0.16, 0.17, 0.19, 0.8},
        CARDS = {
            cardFill  = {0.115, 0.12, 0.13, 0.9},
            cardRing  = {0.25, 0.26, 0.29, 0.8},
            selBottom = {0.19, 0.2, 0.22, 0.95},
            selTop    = {0.27, 0.28, 0.31, 0.95},
            selRing   = {0.8, 0.81, 0.85, 1},
            groupFill = {0.13, 0.135, 0.15, 0.92},
            groupRing = {0.27, 0.28, 0.31, 0.8},
            heading   = {0.92, 0.93, 0.95},
            name      = "ffffff",
            tileSel   = {0.5, 0.52, 0.57, 0.22, 0.3},
            tileDrop  = {0.6, 0.62, 0.68, 0.4},
        },
    },
}


local UI_CONSTANTS = {
    WINDOW_WIDTH = 1020,
    WINDOW_HEIGHT = 400,  -- Changed to match settings baseline for consistency
    BASE_ROW_HEIGHT = 24,  -- Base row height for default font size (12px)
    CONTENT_WIDTH = 950,
    COLUMN_WIDTHS = {
        character = 210,
        standard = 85
    },
    COLORS = {} -- Will be set by GetCurrentTheme()
}
-- Shared with the modules through the addon table. This used to be a global
-- named UI_CONSTANTS, a name generic enough for any other addon to overwrite
-- (or be overwritten by).
PVPHUB._UI_CONSTANTS = UI_CONSTANTS

-- Function to calculate dynamic row height based on font size
local function GetDynamicRowHeight()
    local baseRowHeight = UI_CONSTANTS.BASE_ROW_HEIGHT
    local dynamicHeight = baseRowHeight
    
    return dynamicHeight
end

-- Function to calculate optimal window size based on screen resolution and content
local function CalculateOptimalWindowSize()
    local screenHeight = UIParent:GetHeight()
    local screenWidth = UIParent:GetWidth()
    
    -- Calculate content-based height if we have character data
    local contentHeight = 0
    if PVPHUB_DB then
        local characterCount = 0
        for _, v in pairs(PVPHUB_DB) do
            -- type check: __dbVersion is a number stored alongside the
            -- character tables and would otherwise size the window for a row
            -- that doesn't exist.
            if type(v) == "table" then characterCount = characterCount + 1 end
        end
        
        -- Calculate height based on actual content
        local headerHeight = 120  -- Header area with buttons
        local footerHeight = 60   -- Footer area 
        local dynamicRowHeight = GetDynamicRowHeight()
        local characterRowsHeight = characterCount * dynamicRowHeight
        contentHeight = headerHeight + characterRowsHeight + footerHeight
    end
    
    -- Calculate optimal height using a comfortable minimum
    local settingsBaselineHeight = 420
    local minHeight = settingsBaselineHeight
    local maxHeight = math.min(600, screenHeight * 0.60) -- Activate scrolling sooner
    local optimalHeight
    
    if contentHeight > 0 then
        -- Use content-based height, but never smaller than settings baseline
        optimalHeight = math.min(maxHeight, math.max(minHeight, contentHeight))
    else
        -- Fallback for fresh install: use settings baseline
        optimalHeight = minHeight
    end
    
    -- Calculate optimal width (keep existing width logic but ensure it fits screen)
    local minWidth = 800 -- Minimum usable width
    local maxWidth = math.min(1400, screenWidth * 0.85) -- Max 85% of screen width
    local optimalWidth = math.min(maxWidth, math.max(minWidth, UI_CONSTANTS.WINDOW_WIDTH))
    
    return optimalWidth, optimalHeight
end

-- Function to adjust existing window size to fit current screen resolution
local function AdjustWindowToScreen(window)
    if not window then return end
    
    local screenHeight = UIParent:GetHeight()
    local screenWidth = UIParent:GetWidth()
    local currentWidth = window:GetWidth()
    local currentHeight = window:GetHeight()
    
    -- Ensure window doesn't exceed screen bounds (with some margin)
    local maxAllowedWidth = screenWidth * 0.9
    local maxAllowedHeight = screenHeight * 0.85
    
    local newWidth = math.min(currentWidth, maxAllowedWidth)
    local newHeight = math.min(currentHeight, maxAllowedHeight)
    
    -- Only resize if necessary
    if newWidth ~= currentWidth or newHeight ~= currentHeight then
        window:SetSize(newWidth, newHeight)
        -- Save the new height to settings
        if PVPHUB_SETTINGS.windowSize then
            PVPHUB_SETTINGS.windowSize.height = newHeight
        end
    end
end


local PVPHUB_CONSTANTS = {
    COMPACT_WINDOW = {
        BASE_WIDTH = 135, -- Width for character name column
        COLUMN_WIDTH = 80, -- Width per rating column
        ROW_HEIGHT = 20,
        MIN_WIDTH = 260, -- Minimum window width (must be wide enough so the sort-dropdown
                         -- chevron never overlaps the scale label in the toolbar)
    }
}


-- (Legacy rating tier system - removed as it's no longer used)
-- Keeping this comment for reference in case it's needed in the future


local CURRENCY_TIER_COLORS = {
    {threshold = 0.95, color = "|cffff0000"},
    {threshold = 0.8, color = "|cffff8000"},
    {threshold = 0.6, color = "|cffffff00"},
    {threshold = 0.4, color = "|cff80ff00"},
    {threshold = 0, color = "|cff00ff00"}
}


local COLUMN_HEADERS = {
    { text = "Character",                                                              key = "character",    minWidth = 210 },
    { text = "|T1455894:14|t Honor",                                                  key = "honor",        minWidth = 85  },
    { text = "|T1523630:14|t Conquest",                                               key = "conquest",     minWidth = 100 },
    { text = "|T134128:14|t Helio",                                                   key = "bloodstones",  minWidth = 80  },
    { text = "|T4638431:14|t Tokens",                                                 key = "bloodytokens", minWidth = 85  },
    { text = "|TInterface\\Icons\\achievement_arena_2v2_1:14|t 2v2",                  key = "rating2v2",    minWidth = 80  },
    { text = "|TInterface\\Icons\\achievement_arena_3v3_1:14|t 3v3",                  key = "rating3v3",    minWidth = 80  },
    { text = "|TInterface\\Icons\\ability_dualwield:14|t Shuffle",                    key = "ratingShuffle",minWidth = 90  },
    { text = "|TInterface\\Icons\\achievement_bg_killxenemies_generalsroom:14|t Blitz",key = "ratingBlitz", minWidth = 85  },
    { text = "|TInterface\\Icons\\achievement_pvp_a_15:14|t RBG",                     key = "ratingRBG",    minWidth = 75  },
}

-- Returns COLUMN_HEADERS arranged per the user's custom drag-and-drop order
-- (PVPHUB_SETTINGS.columnOrder, an array of column keys), if any. "character"
-- is always forced first (it's the fixed identifier column — see ReorderColumn,
-- which refuses to move it). Any key present in COLUMN_HEADERS but missing
-- from a saved columnOrder (e.g. a column shipped after the user already
-- customized their order) is appended at the end in its natural
-- COLUMN_HEADERS position, so a stale saved order never silently drops a
-- column. Every render loop that currently walks COLUMN_HEADERS directly
-- should walk this instead so header order and row-data order can't drift
-- apart (see the allValues/values lookup in UpdateContent).
local function GetOrderedColumnHeaders()
    local byKey = {}
    for _, header in ipairs(COLUMN_HEADERS) do
        byKey[header.key] = header
    end

    local ordered = {}
    if byKey.character then
        table.insert(ordered, byKey.character)
    end

    local placed = { character = true }
    local savedOrder = PVPHUB_SETTINGS and PVPHUB_SETTINGS.columnOrder
    if savedOrder then
        for _, key in ipairs(savedOrder) do
            local header = byKey[key]
            if header and not placed[key] then
                table.insert(ordered, header)
                placed[key] = true
            end
        end
    end

    -- Append anything not covered by the saved order (first run, or a
    -- newly-added column key) in COLUMN_HEADERS' own natural order.
    for _, header in ipairs(COLUMN_HEADERS) do
        if not placed[header.key] then
            table.insert(ordered, header)
            placed[header.key] = true
        end
    end

    return ordered
end


local PVP_BRACKETS = {
    { id = 1, key = "rating2v2" },
    { id = 2, key = "rating3v3" },
    { id = 4, key = "ratingRBG" },
    { id = 7, key = "ratingShuffle" },
    { id = 9, key = "ratingBlitz" },
}

-- MMR Bracket mapping (based on MMRTracker)
local MMR_BRACKETS = {
    [0] = "2v2",     -- 2v2 Arena
    [1] = "3v3",     -- 3v3 Arena  
    [3] = "rbg",     -- Rated Battlegrounds
    [6] = "shuffle", -- Solo Shuffle
    [8] = "blitz"    -- Blitz
}

-- Mapping our PVPHUB keys to MMR bracket IDs
local PVPHUB_TO_MMR_BRACKET = {
    rating2v2 = 0,
    rating3v3 = 1,
    ratingRBG = 3,
    ratingShuffle = 6,
    ratingBlitz = 8
}


local DISPLAY_NAMES = {
    honor = "Honor",
    conquest = "Conquest",
    bloodstones = "Heliotrope",
    bloodytokens = "Tokens",
    rating2v2 = "2v2",
    rating3v3 = "3v3",
    ratingShuffle = "Shuffle",
    ratingBlitz = "Blitz",
    ratingRBG = "RBG",
}


-- Spec info cache — GetSpecializationInfoByID is pure: same specID always returns
-- the same data within a session. WoW has ~40 specs so memory cost is negligible.
local _specInfoCache = {}
local function GetCachedSpecInfo(specID)
    if not specID or specID == 0 then return nil end
    if not _specInfoCache[specID] then
        local id, name, _, icon, _, classFile = GetSpecializationInfoByID(specID)
        if id then
            _specInfoCache[specID] = { id = id, name = name, icon = icon, classFile = classFile }
        end
    end
    return _specInfoCache[specID]
end

-- Pre-lobby Solo Shuffle snapshot helpers.
-- The played/won counts are persisted to PVPHUB_DB so a crash or DC mid-lobby
-- can still compute round W/L on reconnect instead of silently showing 0/0.
local function SavePreLobbySnapshot(charKey, played, won)
    if not charKey or not PVPHUB_DB or not PVPHUB_DB[charKey] then return end
    PVPHUB_DB[charKey].shufflePreLobbySnap = { played = played, won = won, timestamp = GetServerTime() }
end

local function ClearPreLobbySnapshot(charKey)
    if charKey and PVPHUB_DB and PVPHUB_DB[charKey] then
        PVPHUB_DB[charKey].shufflePreLobbySnap = nil
    end
end

-- Returns played, won — reads in-memory first, falls back to DB snapshot.
-- Snapshots older than 4 hours are discarded (stale from a previous session's lobby).
local function GetPreLobbySnapshot(charKey)
    local played = PVPHUB._shufflePreLobbyPlayed
    local won    = PVPHUB._shufflePreLobbyWon
    if played == nil or won == nil then
        local snap = charKey and PVPHUB_DB and PVPHUB_DB[charKey]
                     and PVPHUB_DB[charKey].shufflePreLobbySnap
        if snap and snap.timestamp and (GetServerTime() - snap.timestamp) < 14400 then
            played = snap.played
            won    = snap.won
        end
    end
    return played, won
end

-- Currency cap cache — maxQuantity is static within a session (caps don't change mid-play).
-- false is the sentinel for "checked and no cap", preventing repeated lookups for uncapped currencies.
local _currencyCapCache = {}
local function GetCachedCurrencyCap(currencyID)
    if not currencyID then return 0 end
    if _currencyCapCache[currencyID] == nil then
        local info = C_CurrencyInfo.GetCurrencyInfo(currencyID)
        _currencyCapCache[currencyID] = (info and info.maxQuantity and info.maxQuantity > 0)
                                        and info.maxQuantity or false
    end
    return _currencyCapCache[currencyID] or 0
end

-- Data Protection and Backup System
local _lastBackupTime = 0
local _BACKUP_INTERVAL = 300  -- at most once every 5 minutes

-- Recursive deep copy, no depth limit. The old inline copy only went 3
-- levels deep (char -> field -> k2 -> k3), so anything nested deeper (e.g.
-- per-spec MMR history under mmrData) was assigned by reference: later
-- mutations to the "live" table silently corrupted the "backup" too.
local function DeepCopyTable(t)
    local copy = {}
    for k, v in pairs(t) do
        copy[k] = (type(v) == "table") and DeepCopyTable(v) or v
    end
    return copy
end

-- force=true skips the interval throttle. Used at logout, where this is the
-- last chance to capture the session and the 5-minute gate would otherwise
-- drop the final state on the floor.
local function CreateDataBackup(force)
    local now = GetTime()
    if not force and (now - _lastBackupTime) < _BACKUP_INTERVAL then return end
    _lastBackupTime = now

    if not PVPHUB_DB or type(PVPHUB_DB) ~= "table" then
        return
    end
    
    local charCount = 0
    for _, v in pairs(PVPHUB_DB) do
        -- Only count real character tables: __dbVersion is a number living in
        -- the same table and must not make an empty database look populated.
        if type(v) == "table" then charCount = charCount + 1 end
    end

    if charCount > 0 then
        PVPHUB_DB_BACKUP = PVPHUB_DB_BACKUP or {}
        -- One slot.
        --
        -- This copy exists purely so ValidateAndRestoreData can rebuild the DB
        -- if PVPHUB_DB itself comes back corrupted — and that function only
        -- ever reads slot [1]. Slots [2] and [3] each held another full copy
        -- of the database in the saved variables file (about 230 KB apiece
        -- on a large roster, loaded and kept in memory every session).
        -- PVPHUB_DB_ARCHIVE already holds up to three complete dated
        -- snapshots, which covers both a bad slot [1] and deleted data.
        PVPHUB_DB_BACKUP[3] = nil
        PVPHUB_DB_BACKUP[2] = nil
        PVPHUB_DB_BACKUP[1] = {}

        -- Deep copy current data (unbounded depth — see DeepCopyTable)
        for char, data in pairs(PVPHUB_DB) do
            if type(data) == "table" then
                PVPHUB_DB_BACKUP[1][char] = DeepCopyTable(data)
            end
        end
        -- Backup created silently (no chat message to avoid spam)
    end
end

local function ValidateAndRestoreData()
    -- Check if main database is corrupted
    if not PVPHUB_DB or type(PVPHUB_DB) ~= "table" then
        -- Silent: Main database corrupted, attempting restoration
        
        -- Try to restore from backup
        if PVPHUB_DB_BACKUP and PVPHUB_DB_BACKUP[1] and type(PVPHUB_DB_BACKUP[1]) == "table" then
            local charCount = 0
            for _ in pairs(PVPHUB_DB_BACKUP[1]) do charCount = charCount + 1 end
            if charCount > 0 then
                PVPHUB_DB = {}
                for char, data in pairs(PVPHUB_DB_BACKUP[1]) do
                    if type(data) == "table" then
                        PVPHUB_DB[char] = {}
                        for k, v in pairs(data) do
                            PVPHUB_DB[char][k] = v
                        end
                    end
                end
                -- Silent: Data successfully restored from backup
                return true
            end
        end
        
        -- Initialize empty database if no backup available
        PVPHUB_DB = {}
        -- Silent: No backup available, initialized empty database
        return false
    end

    return true
end

-- Single canonical list of what counts as "this character's season-scoped PvP
-- data". rating2v2/rating3v3/ratingRBG/ratingShuffle/ratingBlitz are the
-- "legacy flat" fields every rating display in the addon actually reads (see
-- pvp_tracking.lua's header comment); bracketStats is the richer structure
-- behind them.
--
-- Nothing deletes these any more. The list is now used only to decide what an
-- archive snapshot must capture and what a restore may put back
-- (ArchiveSnapshot / FindDataFromArchive). It previously also drove
-- ClearCharacterSeasonData, which wiped all of it on a detected season change
-- and on the "Start Fresh" button — both of which are gone: season changes are
-- handled by filtering at display time (IsSeasonDataCurrent), and the button
-- was removed along with its popup once that made it pointless.
local SEASON_SCOPED_FIELDS = {
    "conquestWeeklyData", "bloodytokensWeeklyData", "bracketStats", "wlData",
    "mmrHistory", "lastKnownMMR", "mmrData",
    "rating2v2", "rating3v3", "ratingRBG", "ratingShuffle", "ratingBlitz",
}

-- Emergency recovery for the v6.6.0-6.6.2 cap-based season-wipe bug (see
-- CHANGELOG v6.6.3): a mid-season Conquest cap ramp-up could get mistaken
-- for a season change and wipe every character's season-scoped data even
-- though the season hadn't actually changed. CreateDataBackup() snapshots
-- PVPHUB_DB right before that wipe runs, so anyone hit by it still has
-- their pre-wipe data sitting in PVPHUB_DB_BACKUP.
--
-- This only ever fills in fields that are currently nil - it never
-- overwrites data that's already there, so it can't clobber a legitimate
-- season change or an explicit "Reset All Data"/"Start Fresh". It's also
-- restricted to recent wipes (seasonStartTimestamp within the last 7 days):
-- an old backup could predate a genuine season change, and restoring that
-- would reintroduce last season's numbers as if they were current -
-- exactly the bug this whole detection system exists to prevent.
local function FindRecoverableSeasonData()
    if type(PVPHUB_DB) ~= "table" or type(PVPHUB_DB_BACKUP) ~= "table" then
        return nil
    end

    local wipeTimestamp = PVPHUB_SETTINGS.seasonStartTimestamp
    if not wipeTimestamp or (GetServerTime() - wipeTimestamp) > (7 * 24 * 60 * 60) then
        return nil
    end

    local plan = {} -- charKey -> { field = value, ... }
    for _, slotIndex in ipairs({ 1, 2, 3 }) do
        local backupSlot = PVPHUB_DB_BACKUP[slotIndex]
        if type(backupSlot) == "table" then
            for charKey, backupData in pairs(backupSlot) do
                if type(backupData) == "table" and type(PVPHUB_DB[charKey]) == "table" then
                    local liveData = PVPHUB_DB[charKey]
                    for _, field in ipairs(SEASON_SCOPED_FIELDS) do
                        if liveData[field] == nil and backupData[field] ~= nil then
                            plan[charKey] = plan[charKey] or {}
                            if plan[charKey][field] == nil then
                                plan[charKey][field] = backupData[field]
                            end
                        end
                    end
                end
            end
        end
    end

    if not next(plan) then return nil end
    return plan
end

local function ApplyRecoveredSeasonData(plan)
    local charCount = 0
    for charKey, fields in pairs(plan) do
        if type(PVPHUB_DB[charKey]) == "table" then
            for field, value in pairs(fields) do
                PVPHUB_DB[charKey][field] = (type(value) == "table") and DeepCopyTable(value) or value
            end
            charCount = charCount + 1
        end
    end
    return charCount
end

-- Durable pre-wipe snapshot (v6.6.5+), separate from the fast-rotating
-- PVPHUB_DB_BACKUP ring above. That ring exists to survive a crash/corrupted
-- write - it's throttled to once per 5 minutes and only keeps 3 copies, so
-- under normal play it rotates away within well under an hour, which is
-- exactly what let the original season-wipe incident's pre-wipe data get
-- lost before anyone could restore it (see CHANGELOG v6.6.3/v6.6.4).
--
-- This snapshot is event-driven instead of timer-driven: it's taken once,
-- right before any of the three things that clear season-scoped data for
-- every character (the automatic season-boundary wipe, "Start Fresh", and
-- "Reset All Data"), and it simply sits there - untouched by ordinary
-- play - until the next such reset overwrites it. So whenever "something
-- like this happens," there's always exactly one clean recovery point
-- available, no matter how long it's been since.
--
-- PVPHUB_DB_ARCHIVE is the addon's actual safety net, and it exists because
-- neither previous mechanism was one:
--
--   * PVPHUB_DB_BACKUP is a 3-slot ring throttled to one write per 5 minutes.
--     It was built to survive a CORRUPTED WRITE, and for that it's fine — but
--     under normal play it cycles completely within the hour. When a bad
--     season detection wiped 45 characters, every slot had already rotated to
--     post-wipe state before anyone could look. It cannot protect against
--     deletion, only against garbage.
--   * The pre-wipe snapshot that replaced it held exactly ONE state: whatever
--     the last reset overwrote. A second reset destroyed the first one's
--     recovery point.
--
-- This keeps ARCHIVE_MAX dated snapshots spaced at least ARCHIVE_MIN_GAP
-- apart, so they span days rather than minutes, and it only stores
-- season-scoped fields (roughly 35-100 KB per snapshot for a large roster)
-- rather than the whole database.
--
-- Note WoW gives addons no filesystem access — SavedVariables is the only
-- place anything can be written, and it is only flushed on a clean logout or
-- /reload. There is no way to put this somewhere safer.
local ARCHIVE_MAX     = 3
local ARCHIVE_MIN_GAP = 20 * 60 * 60   -- 20h: consecutive logins don't churn it

-- Order-independent checksum of everything a snapshot would store. Used to
-- avoid keeping two archive entries that hold identical data — which is
-- otherwise the normal case, because the forced pre-wipe snapshot and a
-- manual or daily one taken minutes earlier capture the exact same state and
-- burn two of only three slots between them.
--
-- pairs() order is undefined, so this sums per-character values rather than
-- concatenating them: addition is commutative, iteration order isn't.
local function ArchiveSignature()
    if type(PVPHUB_DB) ~= "table" then return 0 end
    local total = 0
    for charKey, data in pairs(PVPHUB_DB) do
        if type(data) == "table" and charKey ~= "settings" then
            local n = #charKey
            for i, field in ipairs(SEASON_SCOPED_FIELDS) do
                local v = data[field]
                if v ~= nil then
                    n = n + i * 7
                    if type(v) == "number" then
                        n = n + v
                    elseif type(v) == "table" then
                        for _, sv in pairs(v) do
                            n = n + 13
                            if type(sv) == "number" then n = n + sv end
                        end
                    end
                end
            end
            -- seasonTag belongs in here too: it decides whether the stored
            -- values count as current, so two snapshots differing only by tag
            -- are NOT the same backup, and skipping one would archive the
            -- stale tag alongside otherwise-identical data.
            n = n + (data.honor or 0) + (data.conquest or 0) + (data.seasonTag or 0)
            total = total + n
        end
    end
    return total
end

-- Drops one entry when over capacity, choosing the one whose removal costs the
-- least history — NOT simply the oldest.
--
-- Dropping the oldest is what lets a bad afternoon erase the good state you're
-- looking for: a season change, then "Start Fresh", then "Reset All Data" each
-- force a snapshot, and three forced writes in a row would flush every older
-- entry. Keeping the newest and the oldest and discarding whichever middle
-- entry sits in the tightest cluster turns "the last three events" into
-- "today, recently, and a while ago" for the same storage.
local function TrimArchive()
    local a = PVPHUB_DB_ARCHIVE
    if type(a) ~= "table" then return end
    while #a > ARCHIVE_MAX do
        if #a <= 2 then
            table.remove(a)
        else
            -- Entries are newest-first. Never consider index 1 (newest) or
            -- #a (oldest); among the rest, drop the one whose neighbours are
            -- closest together in time.
            local dropIndex, smallestSpan = 2, math.huge
            for i = 2, #a - 1 do
                local prev = a[i - 1] and a[i - 1].timestamp
                local next_ = a[i + 1] and a[i + 1].timestamp
                if prev and next_ then
                    local span = prev - next_
                    if span < smallestSpan then
                        smallestSpan, dropIndex = span, i
                    end
                end
            end
            table.remove(a, dropIndex)
        end
    end
end

-- force=true bypasses the spacing rule. Used before anything destructive,
-- where this is the last chance to capture the state about to be lost.
local function ArchiveSnapshot(reason, force)
    if type(PVPHUB_DB) ~= "table" then return end
    PVPHUB_DB_ARCHIVE = type(PVPHUB_DB_ARCHIVE) == "table" and PVPHUB_DB_ARCHIVE or {}

    local now = GetServerTime()
    local newest = PVPHUB_DB_ARCHIVE[1]
    if not force and newest and newest.timestamp
       and (now - newest.timestamp) < ARCHIVE_MIN_GAP then
        return
    end

    -- Identical to what's already on top? Then there is nothing new to keep.
    -- Re-label and re-date the existing entry instead of spending a slot on a
    -- duplicate — the data is the same either way, and this keeps the reason
    -- accurate ("before Start Fresh" is more useful than "manual").
    local signature = ArchiveSignature()
    if newest and newest.signature == signature then
        newest.timestamp = now
        newest.reason    = reason
        return
    end

    local snapshot = {
        timestamp = now,
        reason    = reason,
        season    = PVPHUB_SETTINGS and PVPHUB_SETTINGS.lastKnownSeasonID or 0,
        signature = signature,
        chars     = 0,
        data      = {},
    }

    -- The WHOLE character table is stored, not just the season-scoped fields.
    -- An earlier version archived only those, which left the archive unable to
    -- help after the single most destructive action available: "Reset All Data"
    -- empties PVPHUB_DB entirely, so there was no character entry left to fill
    -- fields back into, and gold/honor/notes/identity were never captured at
    -- all. A backup that cannot recover from the worst case is not a backup.
    -- Measured cost of going full: roughly 2x the season-only payload.
    for charKey, data in pairs(PVPHUB_DB) do
        if type(data) == "table" and charKey ~= "settings" then
            snapshot.data[charKey] = DeepCopyTable(data)
            snapshot.chars = snapshot.chars + 1
        end
    end

    -- An empty snapshot is worse than none: it would push a real one out.
    if snapshot.chars == 0 then return end

    table.insert(PVPHUB_DB_ARCHIVE, 1, snapshot)
    TrimArchive()
end

-- Kept under its old name so existing call sites read naturally: every
-- destructive path forces an archive entry first.
local function SnapshotWipeBackup(reason)
    ArchiveSnapshot("before " .. tostring(reason), true)
end

-- Computes what restoring a given archive snapshot would fill in.
--
-- Same nil-only, never-overwrite contract used everywhere else in this file:
-- it can only put back fields that are currently missing, so it can never
-- clobber newer data or undo a deliberate "Start Fresh". Restoring is always
-- an explicit user action (see /pvphub backups) — after a genuine season
-- change, putting last season's numbers back would recreate the very problem
-- the season handling exists to avoid, and only the player knows which case
-- they're in.
-- Returns a plan describing two distinct kinds of recovery, or nil:
--   plan.fills[charKey]     = { field = value }  -- character exists, add what's missing
--   plan.recreates[charKey] = { whole table }    -- character is gone entirely
--   plan.fillCount / plan.recreateCount
--
-- Recreating whole characters is what makes the archive useful after "Reset
-- All Data"; without it the restore silently did nothing in exactly the case
-- it mattered most.
local function FindDataFromArchive(index)
    if type(PVPHUB_DB) ~= "table" or type(PVPHUB_DB_ARCHIVE) ~= "table" then
        return nil
    end
    local snapshot = PVPHUB_DB_ARCHIVE[index or 1]
    if type(snapshot) ~= "table" or type(snapshot.data) ~= "table" then
        return nil
    end

    local plan = { fills = {}, recreates = {}, fillCount = 0, recreateCount = 0 }

    for charKey, backupData in pairs(snapshot.data) do
        if type(backupData) == "table" then
            local liveData = PVPHUB_DB[charKey]
            if type(liveData) ~= "table" then
                -- Character no longer present at all.
                plan.recreates[charKey] = backupData
                plan.recreateCount = plan.recreateCount + 1
            else
                -- Present: only ever add back season-scoped fields that are
                -- currently missing. Never touch anything already there, so a
                -- restore can't undo newer play or a deliberate Start Fresh.
                local fields = nil
                for _, field in ipairs(SEASON_SCOPED_FIELDS) do
                    if liveData[field] == nil and backupData[field] ~= nil then
                        fields = fields or {}
                        fields[field] = backupData[field]
                    end
                end
                if fields then
                    plan.fills[charKey] = fields
                    plan.fillCount = plan.fillCount + 1
                end
            end
        end
    end

    if plan.fillCount == 0 and plan.recreateCount == 0 then return nil end
    return plan
end

-- Applies a FindDataFromArchive plan. Returns filled, recreated counts.
local function ApplyArchivePlan(plan)
    if type(plan) ~= "table" then return 0, 0 end
    local filled, recreated = 0, 0

    for charKey, fields in pairs(plan.fills or {}) do
        if type(PVPHUB_DB[charKey]) == "table" then
            for field, value in pairs(fields) do
                PVPHUB_DB[charKey][field] = (type(value) == "table")
                                            and DeepCopyTable(value) or value
            end
            filled = filled + 1
        end
    end

    for charKey, whole in pairs(plan.recreates or {}) do
        if PVPHUB_DB[charKey] == nil then
            PVPHUB_DB[charKey] = DeepCopyTable(whole)
            recreated = recreated + 1
        end
    end

    return filled, recreated
end

-- Global Variables with Protection
PVPHUB_DB_BACKUP = PVPHUB_DB_BACKUP or {}
ValidateAndRestoreData() -- Validate data on load
PVPHUB_IGNORED = PVPHUB_IGNORED or {}
-- Guard against a corrupted SavedVariables entry (crash mid-write, manual WTF
-- edit, etc.). Unlike PVPHUB_DB there is no backup to restore from, so the
-- safest recovery is to drop the corrupted value and fall through to defaults
-- below — losing settings is far better than every PVPHUB_SETTINGS.x access
-- for the rest of the file throwing "attempt to index a boolean/string/number".
if PVPHUB_SETTINGS ~= nil and type(PVPHUB_SETTINGS) ~= "table" then
    PVPHUB_SETTINGS = nil
end
PVPHUB_SETTINGS = PVPHUB_SETTINGS or {
    visibleColumns = {
        character = true,
        honor = true,
        conquest = true,
        bloodstones = true,
        bloodytokens = true,
        rating2v2 = true,
        rating3v3 = true,
        ratingShuffle = true,
        ratingBlitz = true,
        ratingRBG = true
    },
    hiddenCharacters = {}, -- List of character keys that should be hidden
    compactMode = {
        enabled = false,
        selectedChars = {},
        showRatings = {
            rating2v2 = true,
            rating3v3 = true,
            ratingShuffle = true,
            ratingBlitz = false,
            ratingRBG = false
        },
        hideBackground = false
    },
    colorTheme = "BLUE",
    welcomeShown = false,
    lastSeenVersion = nil,
    windowScale = 1.0,
    compactWindowScale = 1.0,
    minimap = {
        hide = false,
        minimapPos = 220,  -- Default position angle around minimap
        radius = 80        -- Default distance from minimap center
    },
    selectedFont = "Friz Quadrata TT",
    mainWindow = {
        hideServerNames = false,
        hideNoRatings = false,
        hideWelcomeMessage = false,
        roundedFrame = true,
        showGlow = true,
    },
    honorWarnings = {},  -- Track which characters have been warned about 14k honor
    characterGroups = {
        groups = {
            {name = "No Group", characters = {}, collapsed = false, isDefault = true}
        },
        enabled = false
    }
}



PVPHUB.selectedChar = nil
PVPHUB.frame = CreateFrame("Frame")
PVPHUB.RefreshUI = PVPHUB_RefreshUI

-- Hidden Characters Management
-- Hash set for O(1) lookups; kept in sync with PVPHUB_SETTINGS.hiddenCharacters
local hiddenCharSet = {}

local function RebuildHiddenSet()
    hiddenCharSet = {}
    if PVPHUB_SETTINGS.hiddenCharacters then
        for _, charKey in ipairs(PVPHUB_SETTINGS.hiddenCharacters) do
            hiddenCharSet[charKey] = true
        end
    end
end

local function IsCharacterHidden(charKey)
    return hiddenCharSet[charKey] == true
end

-- True if this character's last recorded activity predates the most-recently
-- detected PvP season boundary (stamped in UpdateCurrencyData). There is no
-- way to query another character's currency/PvP data without logging into
-- it, so a character that hasn't logged in since the season changed is still
-- carrying last season's snapshot - callers use this to dim/flag that
-- instead of presenting it as current. A character with no recorded activity
-- at all has nothing stale to show (this covers both a character PVPHUB has
-- never tracked, and one whose first-ever update hasn't stamped lastSeen
-- yet) - it's just untracked, not "last season's". If no season boundary has
-- been detected yet this install, no character is considered stale either.
local function IsCharacterStaleThisSeason(charKey)
    local data = PVPHUB_DB and PVPHUB_DB[charKey]
    if not data or not data.lastSeen then return false end
    local seasonStart = PVPHUB_SETTINGS and PVPHUB_SETTINGS.seasonStartTimestamp
    if not seasonStart then return false end
    return data.lastSeen < seasonStart
end

local function HideCharacter(charKey)
    if not PVPHUB_SETTINGS.hiddenCharacters then
        PVPHUB_SETTINGS.hiddenCharacters = {}
    end
    
    -- Don't add if already hidden
    if not IsCharacterHidden(charKey) then
        table.insert(PVPHUB_SETTINGS.hiddenCharacters, charKey)
        hiddenCharSet[charKey] = true
        
        -- Get character data for class color
        local charData = PVPHUB_DB[charKey] or {}
        local class = charData.class or "PRIEST"
        local color = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
        local classColorStr = color.colorStr or "ffffffff"
        
        PVPHubPrint("|cff00ff00[PVPHUB]|r Character |c" .. classColorStr .. charKey .. "|r has been hidden.")
        
        -- Force immediate UI refresh
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        if PVPHUB.compactWindow and PVPHUB.UpdateCompactWindow then
            PVPHUB:UpdateCompactWindow()
        end
        
        -- Update hidden characters window if it's open
        if PVPHUB.hiddenCharsWindow and PVPHUB.hiddenCharsWindow:IsVisible() and PVPHUB.hiddenCharsWindow.UpdateContent then
            PVPHUB.hiddenCharsWindow.UpdateContent()
        elseif PVPHUB.hiddenCharsWindow and PVPHUB.hiddenCharsWindow:IsVisible() then
            -- Debug: Window is visible but UpdateContent function is missing
            print("[DEBUG] Hidden chars window is visible but UpdateContent function not found")
        end
    end
end

local function UnhideCharacter(charKey)
    if not PVPHUB_SETTINGS.hiddenCharacters then
        return false
    end
    
    for i, hiddenChar in ipairs(PVPHUB_SETTINGS.hiddenCharacters) do
        if hiddenChar == charKey then
            table.remove(PVPHUB_SETTINGS.hiddenCharacters, i)
            hiddenCharSet[charKey] = nil
            
            -- Get character data for class color
            local charData = PVPHUB_DB[charKey] or {}
            local class = charData.class or "PRIEST"
            local color = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
            local classColorStr = color.colorStr or "ffffffff"
            
            PVPHubPrint("|cff00ff00[PVPHUB]|r Character |c" .. classColorStr .. charKey .. "|r is now visible again.")
            
            -- Force immediate UI refresh
            if PVPHUB.window and PVPHUB.window.UpdateContent then
                PVPHUB.window:UpdateContent()
            end
            if PVPHUB.compactWindow and PVPHUB.UpdateCompactWindow then
                PVPHUB:UpdateCompactWindow()
            end
            
            -- Update hidden characters window if it's open
            if PVPHUB.hiddenCharsWindow and PVPHUB.hiddenCharsWindow:IsVisible() and PVPHUB.hiddenCharsWindow.UpdateContent then
                PVPHUB.hiddenCharsWindow.UpdateContent()
            end
            
            return true
        end
    end
    return false
end

local function GetHiddenCharactersList()
    return PVPHUB_SETTINGS.hiddenCharacters or {}
end

local function GetFullName()
    local name, realm = UnitName("player")
    realm = realm or GetRealmName()
    
    -- Ensure we have valid strings before concatenation
    if not name or name == "" then
        name = "Unknown"
    end
    if not realm or realm == "" then
        realm = "Unknown"
    end
    
    -- Handle potential encoding issues by using string.format for safer concatenation
    local fullName = string.format("%s-%s", name, realm)
    
    -- Additional validation for non-Latin characters
    -- WoW handles Unicode well, but we ensure the result is not empty
    if fullName == "-" or fullName == "" or fullName == "Unknown-Unknown" then
        return nil
    end
    
    return fullName
end

-- Character Groups Helper Functions
local function GetCharacterGroup(charKey)
    if not PVPHUB_SETTINGS.characterGroups or not PVPHUB_SETTINGS.characterGroups.groups then
        return 1 -- Return Ungrouped
    end
    
    for i, group in ipairs(PVPHUB_SETTINGS.characterGroups.groups) do
        for _, char in ipairs(group.characters) do
            if char == charKey then
                return i
            end
        end
    end
    return 1 -- Default to Ungrouped
end

local function MoveCharacterToGroup(charKey, groupIndex)
    if not PVPHUB_SETTINGS.characterGroups or not PVPHUB_SETTINGS.characterGroups.groups then
        return
    end
    
    -- Remove from all groups first
    for _, group in ipairs(PVPHUB_SETTINGS.characterGroups.groups) do
        for j = #group.characters, 1, -1 do
            if group.characters[j] == charKey then
                table.remove(group.characters, j)
            end
        end
    end
    
    -- Add to new group
    if PVPHUB_SETTINGS.characterGroups.groups[groupIndex] then
        table.insert(PVPHUB_SETTINGS.characterGroups.groups[groupIndex].characters, charKey)
    end
end

-- Moves custom group #fromIndex directly in front of beforeGroup (a group
-- table), or behind every other custom group when beforeGroup is nil. Groups
-- are displayed in array order with "No Group" always last, so "behind all
-- custom groups" simply means the end of the array.
local function ReorderGroup(fromIndex, beforeGroup)
    local groups = PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.groups
    if not groups then return end
    local moving = groups[fromIndex]
    if not moving or moving.isDefault or moving == beforeGroup then return end

    table.remove(groups, fromIndex)
    local insertAt = #groups + 1
    if beforeGroup then
        for i, group in ipairs(groups) do
            if group == beforeGroup then insertAt = i; break end
        end
    end
    table.insert(groups, insertAt, moving)
    if insertAt == fromIndex then return end -- ended up where it was

    if PVPHUB.window and PVPHUB.window.UpdateContent then
        PVPHUB.window:UpdateContent()
    end
end

-- Drag-and-drop for character group headers, the vertical counterpart of the
-- column drag (GetColumnDragGhost): the ghost keeps the grab point under the
-- cursor and eases after it, the drop slot is worked out every frame from the
-- cursor against the group header layout UpdateContent records
-- (f.groupHeaderLayout), and a marker eases into the gap the group will land
-- in. Dragging near the top or bottom edge of the list scrolls it. Dropping
-- on the group's own spot, or with the cursor well outside the window, does
-- nothing. A singleton child of the main window, created on the first drag.
local function GetGroupDragGhost(parentWindow)
    local ghost = PVPHUB._groupDragGhost
    if ghost then return ghost end

    local FOLLOW_SPEED = 22     -- easing per second; higher follows tighter
    local EDGE_ZONE = 28        -- auto-scroll when this close to the list's edge
    local EDGE_SPEED = 420      -- max auto-scroll speed, window units per second

    ghost = CreateFrame("Frame", nil, parentWindow)
    ghost:SetFrameStrata("TOOLTIP")
    ghost:Hide()

    -- Background matches the header bar, slightly brighter to show it's "held"
    local bg = ghost:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.18, 0.22, 0.35, 0.92)

    -- Blue highlight border (top + bottom lines)
    local borderTop = ghost:CreateTexture(nil, "BORDER")
    borderTop:SetPoint("TOPLEFT", ghost, "TOPLEFT", 0, 0)
    borderTop:SetPoint("TOPRIGHT", ghost, "TOPRIGHT", 0, 0)
    borderTop:SetHeight(1)
    borderTop:SetColorTexture(0.3, 0.6, 1, 0.9)
    local borderBot = ghost:CreateTexture(nil, "BORDER")
    borderBot:SetPoint("BOTTOMLEFT", ghost, "BOTTOMLEFT", 0, 0)
    borderBot:SetPoint("BOTTOMRIGHT", ghost, "BOTTOMRIGHT", 0, 0)
    borderBot:SetHeight(1)
    borderBot:SetColorTexture(0.3, 0.6, 1, 0.9)

    -- Collapse/expand icon (same position as the real header: LEFT+8)
    local icon = ghost:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("LEFT", ghost, "LEFT", 8, 0)
    ghost.icon = icon

    -- Group name + count (same layout as the real header: icon RIGHT + 6)
    local label = ghost:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("LEFT", ghost, "LEFT", 30, 0)
    label:SetPoint("RIGHT", ghost, "RIGHT", -6, 0)
    label:SetJustifyH("LEFT")
    ghost.label = label

    -- Insertion marker in the gap the group will drop into. A child of the
    -- ghost, so hiding the ghost hides it too.
    local marker = CreateFrame("Frame", nil, ghost)
    marker:SetHeight(4)
    local markerBar = marker:CreateTexture(nil, "OVERLAY")
    markerBar:SetPoint("LEFT", marker, "LEFT", 0, 0)
    markerBar:SetPoint("RIGHT", marker, "RIGHT", 0, 0)
    markerBar:SetHeight(2)
    markerBar:SetColorTexture(0.35, 0.78, 1, 1)
    local markerCap = marker:CreateTexture(nil, "OVERLAY")
    markerCap:SetPoint("LEFT", marker, "LEFT", 0, 0)
    markerCap:SetSize(3, 10)
    markerCap:SetColorTexture(0.35, 0.78, 1, 1)
    marker:Hide()
    ghost.marker = marker

    -- Cursor Y in the main window's units, measured down from its top edge
    -- (so it's negative inside the window, like the SetPoint offsets).
    local function CursorY()
        local _, y = GetCursorPosition()
        return y / parentWindow:GetEffectiveScale() - (parentWindow:GetTop() or 0)
    end
    -- A frame's top/bottom/left in the same units, relative to the window.
    local function TopOf(frame) return (frame:GetTop() or 0) - (parentWindow:GetTop() or 0) end
    local function BottomOf(frame) return (frame:GetBottom() or 0) - (parentWindow:GetTop() or 0) end

    -- Starts a drag for one entry of f.groupHeaderLayout.
    function ghost:Begin(entry, iconTexture, text, font)
        local header = entry.frame
        self.entry = entry
        self.grabOffset = CursorY() - TopOf(header)
        self.left = (header:GetLeft() or 0) - (parentWindow:GetLeft() or 0)
        self.curY, self.markerY = nil, nil
        self.hasTarget, self.targetBefore = false, nil
        self.fade = 0
        self:SetSize(header:GetWidth(), header:GetHeight())
        self.marker:SetWidth(header:GetWidth())
        self.icon:SetTexture(iconTexture)
        self.label:SetText(text)
        SafeSetFont(self.label, font, 13, "OUTLINE")
        self.marker:Hide()
        self:SetAlpha(0)
        self:Show()
    end

    -- Ends the drag. Returns the dragged group's index, whether there is a
    -- drop target, and the group to insert before (nil = after all custom
    -- groups).
    function ghost:End()
        local index = self.entry and self.entry.index
        local hasTarget, before = self.hasTarget, self.targetBefore
        self.entry, self.hasTarget, self.targetBefore = nil, false, nil
        self:Hide()
        return index, hasTarget, before
    end

    ghost:SetScript("OnUpdate", function(self, elapsed)
        local entry, layout = self.entry, parentWindow.groupHeaderLayout
        local scrollFrame = parentWindow.scrollFrame
        if not entry or not layout or not scrollFrame then return end
        local cursorY = CursorY()

        -- Auto-scroll when held near the top or bottom of the list.
        local listTop, listBottom = TopOf(scrollFrame), BottomOf(scrollFrame)
        local scroll, maxScroll = scrollFrame:GetVerticalScroll(), scrollFrame:GetVerticalScrollRange()
        if cursorY > listTop - EDGE_ZONE and scroll > 0 then
            local depth = math.min(1, (cursorY - (listTop - EDGE_ZONE)) / EDGE_ZONE)
            scrollFrame:SetVerticalScroll(math.max(0, scroll - EDGE_SPEED * depth * elapsed))
        elseif cursorY < listBottom + EDGE_ZONE and scroll < maxScroll then
            local depth = math.min(1, ((listBottom + EDGE_ZONE) - cursorY) / EDGE_ZONE)
            scrollFrame:SetVerticalScroll(math.min(maxScroll, scroll + EDGE_SPEED * depth * elapsed))
        end

        -- Follow the cursor within the visible list, eased.
        local height = self:GetHeight()
        local targetY = cursorY - self.grabOffset
        targetY = math.min(listTop, math.max(listBottom + height, targetY))
        local blend = math.min(1, elapsed * FOLLOW_SPEED)
        self.curY = self.curY and (self.curY + (targetY - self.curY) * blend) or targetY
        self:SetPoint("TOPLEFT", parentWindow, "TOPLEFT", self.left, self.curY)

        -- Drop slot: in front of the first other custom group whose header
        -- sits below the ghost's middle, else behind all custom groups.
        local center = targetY - height / 2
        local before, beforeTop, afterSource, sourceSeen
        local defaultTop
        for _, item in ipairs(layout) do
            local itemTop = TopOf(item.frame)
            if item.isDefault then
                defaultTop = itemTop
            elseif item.index == entry.index then
                sourceSeen = true
            else
                if sourceSeen and afterSource == nil then afterSource = item end
                local itemCenter = itemTop - item.frame:GetHeight() / 2
                if not before and itemCenter < center then
                    before, beforeTop = item, itemTop
                end
            end
        end
        local slotTop = beforeTop or defaultTop

        -- Same spot it already has: the group right after it, or the end
        -- when it is already the last custom group.
        local isNoOp = (before == afterSource)
        local inside = parentWindow:IsMouseOver(40, -40, -40, 40)
        if inside and not isNoOp and slotTop then
            self.hasTarget = true
            self.targetBefore = before and before.group or nil
            local markerY = slotTop + 1
            self.markerY = self.markerY and (self.markerY + (markerY - self.markerY) * blend) or markerY
            self.marker:SetPoint("LEFT", parentWindow, "TOPLEFT", self.left, self.markerY)
            self.marker:Show()
        else
            self.hasTarget, self.targetBefore = false, nil
            self.markerY = nil
            self.marker:Hide()
        end

        -- Quick fade-in; dimmed while the drop would do nothing.
        self.fade = math.min(1, (self.fade or 0) + elapsed * 8)
        self:SetAlpha(self.fade * ((inside and not isNoOp) and 0.95 or 0.55))
    end)

    PVPHUB._groupDragGhost = ghost
    return ghost
end

-- Moves a Characters-tab data column (see GetOrderedColumnHeaders above)
-- directly in front of beforeKey, or, when that's nil, directly behind
-- afterKey. "character" is the fixed identifier column and never moves — the
-- drag handlers wired onto each column's hoverBtn also refuse to start a
-- drag from it in the first place, this is just a second guard.
local function ReorderColumn(fromKey, beforeKey, afterKey)
    local anchorKey = beforeKey or afterKey
    if not fromKey or not anchorKey or fromKey == anchorKey then return end
    if fromKey == "character" or anchorKey == "character" then return end

    -- Seed columnOrder from the current effective order the first time a
    -- drag happens, so reordering one column doesn't reset the rest back to
    -- COLUMN_HEADERS' natural order.
    if not PVPHUB_SETTINGS.columnOrder then
        local seeded = {}
        for _, header in ipairs(GetOrderedColumnHeaders()) do
            if header.key ~= "character" then
                table.insert(seeded, header.key)
            end
        end
        PVPHUB_SETTINGS.columnOrder = seeded
    end

    local order = PVPHUB_SETTINGS.columnOrder
    local fromIndex
    for i, key in ipairs(order) do
        if key == fromKey then fromIndex = i; break end
    end
    if not fromIndex then return end

    local moved = table.remove(order, fromIndex)
    local insertAt
    for i, key in ipairs(order) do
        if key == anchorKey then
            insertAt = beforeKey and i or (i + 1)
            break
        end
    end
    -- Anchor not found (shouldn't happen) or the column ends up where it
    -- was: put it back and skip the rebuild.
    table.insert(order, insertAt or fromIndex, moved)
    if not insertAt or insertAt == fromIndex then return end

    if PVPHUB.window and PVPHUB.window.UpdateContent then
        PVPHUB.window:UpdateContent()
    end
end

-- Drag-and-drop for the Characters tab's column headers.
--
-- The ghost is a translucent copy of the column (a label chip plus a band
-- down to the last row) that follows the cursor horizontally. It keeps the
-- spot where the header was grabbed under the cursor, eases toward the cursor
-- each frame instead of snapping, and stays within the movable columns.
--
-- The drop slot is worked out every frame from the ghost's position against
-- the column layout UpdateContent records (f.columnLayout), not from which
-- header the mouse happens to be over, so a drop works anywhere over the
-- table. A marker eases into the gap the column will land in. Dropping on the
-- column's own spot, or with the cursor pulled well outside the window,
-- changes nothing (the ghost dims to show that).
--
-- The ghost is a child of the main window so its offsets share the window's
-- own scale. It's a singleton created on the first drag; parentWindow is the
-- main window (f), passed in because this lives at file scope.
local function GetColumnDragGhost(parentWindow)
    local ghost = PVPHUB._columnDragGhost
    if ghost then return ghost end

    local TOP_Y, BOTTOM_Y = -82, 60   -- same vertical span as the column hover highlight
    local FOLLOW_SPEED = 22           -- easing per second; higher follows tighter

    ghost = CreateFrame("Frame", nil, parentWindow)
    ghost:SetFrameStrata("TOOLTIP")
    ghost:Hide()

    -- Soft tint spanning the whole strip, so the entire column reads as
    -- "being moved" rather than just its header.
    local bg = ghost:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.25, 0.55, 1, 0.16)

    local borderLeft = ghost:CreateTexture(nil, "BORDER")
    borderLeft:SetPoint("TOPLEFT", ghost, "TOPLEFT", 0, 0)
    borderLeft:SetPoint("BOTTOMLEFT", ghost, "BOTTOMLEFT", 0, 0)
    borderLeft:SetWidth(2)
    borderLeft:SetColorTexture(0.3, 0.6, 1, 0.9)
    local borderRight = ghost:CreateTexture(nil, "BORDER")
    borderRight:SetPoint("TOPRIGHT", ghost, "TOPRIGHT", 0, 0)
    borderRight:SetPoint("BOTTOMRIGHT", ghost, "BOTTOMRIGHT", 0, 0)
    borderRight:SetWidth(2)
    borderRight:SetColorTexture(0.3, 0.6, 1, 0.9)

    -- Header-style label chip at the top of the strip, so the column is
    -- still identifiable while shown as a full vertical band.
    local labelBG = ghost:CreateTexture(nil, "ARTWORK")
    labelBG:SetPoint("TOPLEFT", ghost, "TOPLEFT", 0, 0)
    labelBG:SetPoint("TOPRIGHT", ghost, "TOPRIGHT", 0, 0)
    labelBG:SetHeight(26)
    labelBG:SetColorTexture(0.18, 0.22, 0.35, 0.92)

    local label = ghost:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    label:SetPoint("TOP", labelBG, "TOP", 0, -7)
    label:SetJustifyH("CENTER")
    ghost.label = label

    -- Insertion marker in the gap the column will drop into. A child of the
    -- ghost, so hiding the ghost (window refresh, tab switch) hides it too.
    local marker = CreateFrame("Frame", nil, ghost)
    marker:SetWidth(6)
    local markerBar = marker:CreateTexture(nil, "OVERLAY")
    markerBar:SetPoint("TOP", marker, "TOP", 0, 0)
    markerBar:SetPoint("BOTTOM", marker, "BOTTOM", 0, 0)
    markerBar:SetWidth(2)
    markerBar:SetColorTexture(0.35, 0.78, 1, 1)
    local markerCap = marker:CreateTexture(nil, "OVERLAY")
    markerCap:SetPoint("TOP", marker, "TOP", 0, 0)
    markerCap:SetSize(10, 3)
    markerCap:SetColorTexture(0.35, 0.78, 1, 1)
    marker:Hide()
    ghost.marker = marker

    -- Cursor X in the main window's own coordinate units (same units as
    -- GetLeft() and as the column layout), whatever its scale.
    local function CursorX()
        return GetCursorPosition() / parentWindow:GetEffectiveScale() - (parentWindow:GetLeft() or 0)
    end

    -- Starts a drag for one entry of f.columnLayout.
    function ghost:Begin(column, text, font)
        self.column = column
        self.grabOffset = CursorX() - column.left
        self.curX, self.markerX = nil, nil
        self.targetBefore, self.targetAfter = nil, nil
        self.fade = 0
        self:SetWidth(column.width)
        self.label:SetText(text)
        SafeSetFont(self.label, font, 12, "OUTLINE")
        self.marker:Hide()
        self:SetAlpha(0)
        self:Show()
    end

    -- Ends the drag. Returns the dragged column's key and the drop target
    -- (beforeKey, afterKey); both targets are nil when the drop is a no-op.
    function ghost:End()
        local key = self.column and self.column.key
        local beforeKey, afterKey = self.targetBefore, self.targetAfter
        self.column, self.targetBefore, self.targetAfter = nil, nil, nil
        self:Hide()
        return key, beforeKey, afterKey
    end

    ghost:SetScript("OnUpdate", function(self, elapsed)
        local column, layout = self.column, parentWindow.columnLayout
        if not column or not layout then return end

        -- Keep the ghost over the movable columns.
        local minLeft, maxRight
        for _, col in ipairs(layout) do
            if col.movable then
                minLeft = minLeft or col.left
                maxRight = col.left + col.width
            end
        end
        if not minLeft then return end
        local targetX = CursorX() - self.grabOffset
        targetX = math.max(minLeft, math.min(maxRight - column.width, targetX))

        -- Ease toward the cursor rather than snapping to it.
        local blend = math.min(1, elapsed * FOLLOW_SPEED)
        self.curX = self.curX and (self.curX + (targetX - self.curX) * blend) or targetX
        self:SetPoint("TOPLEFT", parentWindow, "TOPLEFT", self.curX, TOP_Y)
        self:SetPoint("BOTTOMLEFT", parentWindow, "BOTTOMLEFT", self.curX, BOTTOM_Y)

        -- Drop slot: the dragged column goes behind every other movable
        -- column whose middle lies left of the ghost's middle.
        local center = targetX + column.width / 2
        local others, insertAfter, sourcePos = 0, 0, 0
        local beforeKey, beforeLeft, afterKey, afterRight
        for _, col in ipairs(layout) do
            if col.movable then
                if col.key == column.key then
                    sourcePos = others + 1
                else
                    others = others + 1
                    if col.left + col.width / 2 < center then
                        insertAfter = others
                        afterKey, afterRight = col.key, col.left + col.width
                    elseif not beforeKey then
                        beforeKey, beforeLeft = col.key, col.left
                    end
                end
            end
        end

        -- Pulling the cursor well outside the window cancels the drop.
        local inside = parentWindow:IsMouseOver(40, -40, -40, 40)
        local isNoOp = (insertAfter + 1 == sourcePos)
        if inside and not isNoOp then
            self.targetBefore = beforeKey
            self.targetAfter = (not beforeKey) and afterKey or nil
            local slotX = beforeKey and beforeLeft or afterRight
            self.markerX = self.markerX and (self.markerX + (slotX - self.markerX) * blend) or slotX
            self.marker:SetPoint("TOP", parentWindow, "TOPLEFT", self.markerX, TOP_Y)
            self.marker:SetPoint("BOTTOM", parentWindow, "BOTTOMLEFT", self.markerX, BOTTOM_Y)
            self.marker:Show()
        else
            self.targetBefore, self.targetAfter = nil, nil
            self.markerX = nil
            self.marker:Hide()
        end

        -- Quick fade-in; dimmed while the drop would do nothing.
        self.fade = math.min(1, (self.fade or 0) + elapsed * 8)
        self:SetAlpha(self.fade * ((inside and not isNoOp) and 0.95 or 0.55))
    end)

    PVPHUB._columnDragGhost = ghost
    return ghost
end

-- Function to show the group management window
function PVPHUB:ShowGroupManagementWindow()
    if PVPHUB.groupMgmtWindow then
        PVPHUB.groupMgmtWindow:Show()
        PVPHUB.groupMgmtWindow:UpdateContent()
        return
    end
    
    local window = CreateFrame("Frame", "PVPHUBGroupManagementWindow", UIParent, "BackdropTemplate")
    window:SetSize(500, 400)
    window:SetPoint("CENTER")
    window:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        tile = false,
        edgeSize = 2,
        insets = { left = 2, right = 2, top = 2, bottom = 2 }
    })
    local bgColor = UI_CONSTANTS.COLORS.BG_COLOR
    window:SetBackdropColor(bgColor[1], bgColor[2], bgColor[3], 0.95)
    window:SetBackdropBorderColor(unpack(UI_CONSTANTS.COLORS.BORDER_COLOR))
    window:SetFrameStrata("DIALOG")
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetClampedToScreen(true)
    
    -- Title
    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -15)
    title:SetText("|TInterface\\Icons\\INV_Misc_GroupLooking:20|t Manage Character Groups")
    title:SetTextColor(unpack(UI_CONSTANTS.COLORS.ACCENT_COLOR))
    
    -- Drag to move
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    
    -- Close button
    local closeBtn = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", -5, -5)
    closeBtn:SetScript("OnClick", function() window:Hide() end)
    
    -- Enable/Disable grouping checkbox
    local enableCheckbox = CreateFrame("CheckButton", nil, window, "UICheckButtonTemplate")
    enableCheckbox:SetPoint("TOPLEFT", 20, -50)
    enableCheckbox:SetSize(24, 24)
    enableCheckbox.Text = enableCheckbox:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    enableCheckbox.Text:SetPoint("LEFT", enableCheckbox, "RIGHT", 5, 0)
    enableCheckbox.Text:SetText("Enable Character Grouping")
    enableCheckbox:SetChecked(PVPHUB_SETTINGS.characterGroups.enabled or false)
    enableCheckbox:SetScript("OnClick", function(self)
        PVPHUB_SETTINGS.characterGroups.enabled = self:GetChecked()
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        window:UpdateContent()
    end)
    
    -- Scroll frame for groups
    local scrollFrame = CreateFrame("ScrollFrame", nil, window, "ScrollFrameTemplate")
    PVPHUB.EnableSmoothScroll(scrollFrame, 40)
    scrollFrame:SetPoint("TOPLEFT", 20, -85)
    scrollFrame:SetPoint("BOTTOMRIGHT", -40, 80)
    PVPHUB._ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS)
    
    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetSize(440, 1)
    scrollFrame:SetScrollChild(scrollChild)
    window.scrollChild = scrollChild
    
    -- Add Group button
    local addGroupBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    addGroupBtn:SetSize(120, 25)
    addGroupBtn:SetPoint("BOTTOMLEFT", 20, 45)
    addGroupBtn:SetText(CreateAtlasMarkup("editmode-new-layout-plus", 12, 12) .. " Add Group")
    addGroupBtn:SetScript("OnClick", function()
        PVPHUB.ShowDialog("PVPHUB_ADD_GROUP")
    end)

    -- Close button at bottom
    local bottomCloseBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    bottomCloseBtn:SetSize(100, 25)
    bottomCloseBtn:SetPoint("BOTTOMRIGHT", -20, 45)
    bottomCloseBtn:SetText("Close")
    bottomCloseBtn:SetScript("OnClick", function() window:Hide() end)

    -- Info text
    local infoText = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    infoText:SetPoint("BOTTOM", 0, 15)
    infoText:SetText("Drag characters between groups in the main window")
    infoText:SetTextColor(0.7, 0.7, 0.7, 1)
    
    -- Update content function
    function window:UpdateContent()
        -- Clear existing content
        local children = {scrollChild:GetChildren()}
        for _, child in ipairs(children) do
            child:Hide()
            child:SetParent(nil)
        end
        
        local yOffset = -10
        local groups = PVPHUB_SETTINGS.characterGroups.groups or {}
        
        for i, group in ipairs(groups) do
            -- Group frame
            local groupFrame = CreateFrame("Frame", nil, scrollChild, "BackdropTemplate")
            groupFrame:SetPoint("TOPLEFT", 10, yOffset)
            groupFrame:SetSize(400, 60)
            groupFrame:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8x8",
                edgeFile = "Interface\\Buttons\\WHITE8x8",
                tile = false,
                edgeSize = 1,
                insets = { left = 1, right = 1, top = 1, bottom = 1 }
            })
            groupFrame:SetBackdropColor(0.2, 0.2, 0.2, 0.5)
            groupFrame:SetBackdropBorderColor(0.5, 0.5, 0.5, 1)
            
            -- Group name
            local nameText = groupFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
            nameText:SetPoint("TOPLEFT", 10, -10)
            nameText:SetText(group.name)
            nameText:SetTextColor(unpack(UI_CONSTANTS.COLORS.ACCENT_COLOR))
            
            -- Character count
            local countText = groupFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            countText:SetPoint("TOPLEFT", 10, -32)
            countText:SetText(string.format("%d character(s)", #group.characters))
            countText:SetTextColor(0.8, 0.8, 0.8, 1)
            
            -- Can't delete Ungrouped or if it's the only group
            if not group.isDefault and #groups > 1 then
                -- Rename button
                local renameBtn = CreateFrame("Button", nil, groupFrame, "UIPanelButtonTemplate")
                renameBtn:SetSize(70, 22)
                renameBtn:SetPoint("TOPRIGHT", -90, -8)
                renameBtn:SetText("Rename")
                renameBtn:SetScript("OnClick", function()
                    PVPHUB._renameGroupCtx = { groupIndex = i, groupName = group.name }
                    PVPHUB.ShowDialog("PVPHUB_RENAME_GROUP")
                end)
                -- Delete button
                local deleteBtn = CreateFrame("Button", nil, groupFrame, "UIPanelButtonTemplate")
                deleteBtn:SetSize(70, 22)
                deleteBtn:SetPoint("TOPRIGHT", -10, -8)
                deleteBtn:SetText("Delete")
                deleteBtn.pvpDanger = true   -- red in the modern button style
                deleteBtn:SetScript("OnClick", function()
                    PVPHUB._deleteGroupCtx = { groupIndex = i }
                    PVPHUB.Dialogs["PVPHUB_DELETE_GROUP"].text = "Delete group '" .. group.name .. "'?\n\nCharacters will be moved to Ungrouped."
                    PVPHUB.ShowDialog("PVPHUB_DELETE_GROUP")
                end)
            end
            
            yOffset = yOffset - 70
        end

        scrollChild:SetHeight(math.abs(yOffset) + 20)
        -- Rows are rebuilt every time, so their buttons get skinned here
        if PVPHUB.UI then PVPHUB.UI.SkinDescendants(window) end
    end

    if PVPHUB.UI then
        PVPHUB.UI.SkinWindow(window)
        PVPHUB.UI.SkinCloseButton(closeBtn)
    end
    window:UpdateContent()
    PVPHUB.groupMgmtWindow = window
end



-- Backup browser (Settings > Advanced > Manage Backups).
--
-- The restore path existed only as a slash command, which is no use in the
-- situation it was built for: someone whose data has just vanished is not
-- going to discover /pvphub restore. This lists what's actually recoverable
-- and puts a button next to it.
--
-- Rebuilt from scratch on every open rather than pooled — it shows at most
-- ARCHIVE_MAX rows, opens rarely, and the contents change between openings.
local function ShowBackupsWindow()
    if PVPHUB.backupsWindow then
        PVPHUB.backupsWindow:Show()
        PVPHUB.backupsWindow.UpdateContent()
        return
    end

    local window = CreateFrame("Frame", "PVPHUBBackupsWindow", UIParent, "BackdropTemplate")
    window:SetSize(470, 340)
    window:SetPoint("CENTER")
    window:SetBackdrop({
        bgFile   = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 8, right = 8, top = 8, bottom = 8 }
    })
    window:SetBackdropColor(0.1, 0.1, 0.1, 0.9)
    window:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)
    window:SetFrameStrata("DIALOG")
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetClampedToScreen(true)
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    tinsert(UISpecialFrames, "PVPHUBBackupsWindow")

    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", window, "TOP", 0, -15)
    title:SetText("Data Backups")
    title:SetTextColor(1, 0.8, 0, 1)

    local note = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    note:SetPoint("TOP", window, "TOP", 0, -38)
    note:SetWidth(420)
    note:SetJustifyH("CENTER")
    note:SetWordWrap(true)
    note:SetText("Taken automatically at login, at logout, and before anything that clears data. Restoring only fills in what's missing — it never overwrites data you still have.")
    note:SetTextColor(0.65, 0.65, 0.65, 1)

    local closeBtn = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -5, -5)
    closeBtn:SetScript("OnClick", function() window:Hide() end)

    local scrollFrame = CreateFrame("ScrollFrame", nil, window, "ScrollFrameTemplate")
    PVPHUB.EnableSmoothScroll(scrollFrame, 40)
    scrollFrame:SetPoint("TOPLEFT", window, "TOPLEFT", 18, -82)
    scrollFrame:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -38, 50)
    PVPHUB._ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS)
    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollFrame:SetScrollChild(scrollChild)
    scrollChild:SetSize(400, 200)

    local emptyMsg = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    emptyMsg:SetPoint("TOP", scrollChild, "TOP", 0, -40)
    emptyMsg:SetWidth(380)
    emptyMsg:SetJustifyH("CENTER")
    emptyMsg:SetWordWrap(true)
    emptyMsg:SetTextColor(0.7, 0.7, 0.7, 1)

    local backupNowBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    backupNowBtn:SetSize(150, 25)
    backupNowBtn:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 20, 15)
    backupNowBtn:SetText("Back Up Now")
    backupNowBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
        GameTooltip:SetText("Create a backup now", 1, 0.8, 0)
        GameTooltip:AddLine("Useful before doing anything risky. Backups otherwise happen at most once a day.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    backupNowBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Rows are recreated per refresh; keep handles so the previous set can be
    -- released first (otherwise every refresh would stack another set on top).
    local rows = {}

    -- When a backup was taken, as an absolute date — "34 minutes ago" is the
    -- wrong unit for a backup browser, where the question is which day you
    -- want to go back to. The relative age is kept as a secondary hint.
    --
    -- SecondsToTime(0) returns an empty string, which rendered a heading of
    -- just " ago" for a snapshot taken seconds earlier, so anything under a
    -- minute is worded rather than formatted.
    local function FormatWhen(ts)
        if not ts then return "unknown time", "" end
        local absolute = date("%d.%m.%Y  %H:%M", ts)
        local age = GetServerTime() - ts
        local relative
        if age < 60 then
            relative = "just now"
        elseif SecondsToTime then
            relative = SecondsToTime(age) .. " ago"
        else
            relative = math.floor(age / 60) .. " min ago"
        end
        return absolute, relative
    end

    function window.UpdateContent()
        for _, r in ipairs(rows) do
            r:Hide()
            r:SetParent(nil)
        end
        wipe(rows)

        local archive = type(PVPHUB_DB_ARCHIVE) == "table" and PVPHUB_DB_ARCHIVE or {}
        if #archive == 0 then
            emptyMsg:SetText("No backups yet.\n\nOne is created shortly after you log in, so this fills up on its own.")
            emptyMsg:Show()
            scrollChild:SetHeight(200)
            return
        end
        emptyMsg:Hide()

        local y = -6
        for i, snap in ipairs(archive) do
            local row = CreateFrame("Frame", nil, scrollChild, "BackdropTemplate")
            row:SetSize(390, 62)
            row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 4, y)
            row:SetBackdrop({
                bgFile   = "Interface\\Buttons\\WHITE8x8",
                edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                tile = false, edgeSize = 10,
                insets = { left = 3, right = 3, top = 3, bottom = 3 },
            })
            row:SetBackdropColor(1, 1, 1, 0.04)
            row:SetBackdropBorderColor(0.35, 0.35, 0.42, 0.8)

            local absolute, relative = FormatWhen(snap.timestamp)
            local heading = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            heading:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -8)
            heading:SetText(string.format("%s  |cff888888(%s)|r", absolute, snap.reason or "snapshot"))
            heading:SetTextColor(1, 1, 1, 1)

            local plan = FindDataFromArchive(i)
            local detail = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            detail:SetPoint("TOPLEFT", heading, "BOTTOMLEFT", 0, -4)
            detail:SetWidth(250)
            detail:SetJustifyH("LEFT")

            if not plan then
                detail:SetText(string.format("|cff777777%s|r — %d characters saved, nothing missing right now",
                    relative, snap.chars or 0))
                detail:SetTextColor(0.6, 0.6, 0.6, 1)
            else
                local bits = {}
                if plan.recreateCount > 0 then
                    table.insert(bits, string.format("%d character(s) missing entirely", plan.recreateCount))
                end
                if plan.fillCount > 0 then
                    table.insert(bits, string.format("%d with missing season data", plan.fillCount))
                end
                detail:SetText(string.format("|cff777777%s|r — %d saved, |cffffd100can restore: %s|r",
                    relative, snap.chars or 0, table.concat(bits, ", ")))
                detail:SetTextColor(0.85, 0.85, 0.85, 1)
            end

            local restoreBtn = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
            restoreBtn:SetSize(96, 24)
            restoreBtn:SetPoint("RIGHT", row, "RIGHT", -10, 0)
            restoreBtn:SetText("Restore")
            restoreBtn:SetEnabled(plan ~= nil)
            -- A disabled button drops mouse scripts, which would silently
            -- swallow the tooltip explaining WHY it's disabled.
            restoreBtn:SetMotionScriptsWhileDisabled(true)
            if plan then
                restoreBtn:SetScript("OnClick", function()
                    local what = {}
                    if plan.recreateCount > 0 then
                        table.insert(what, string.format("bring back %d character(s) that are missing entirely", plan.recreateCount))
                    end
                    if plan.fillCount > 0 then
                        table.insert(what, string.format("fill in missing season data for %d character(s)", plan.fillCount))
                    end
                    PVPHUB._pendingWipeRestorePlan = plan
                    PVPHUB.ShowDialog("PVPHUB_RESTORE_LAST_WIPE", string.format(
                        "Restore from the backup taken %s (%s)?\n\nThis will %s.\n\nNothing you currently have is overwritten.",
                        absolute, snap.reason or "snapshot", table.concat(what, ", and ")))
                end)
            else
                restoreBtn:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                    GameTooltip:SetText("Nothing to restore", 1, 0.8, 0)
                    GameTooltip:AddLine("Your current data already contains everything this backup holds.", 1, 1, 1, true)
                    GameTooltip:Show()
                end)
                restoreBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
            end

            table.insert(rows, row)
            y = y - 68
        end

        scrollChild:SetHeight(math.abs(y) + 10)
        -- Rows are rebuilt every time, so their buttons get skinned here
        if PVPHUB.UI then PVPHUB.UI.SkinDescendants(window) end
    end

    backupNowBtn:SetScript("OnClick", function()
        ArchiveSnapshot("manual", true)
        window.UpdateContent()
    end)

    if PVPHUB.UI then
        PVPHUB.UI.SkinWindow(window)
        PVPHUB.UI.SkinCloseButton(closeBtn)
    end
    window.UpdateContent()
    PVPHUB.backupsWindow = window
end

-- Function to show the hidden characters management window
local function ShowHiddenCharactersWindow()
    if PVPHUB.hiddenCharsWindow then
        PVPHUB.hiddenCharsWindow:Show()
        PVPHUB.hiddenCharsWindow.UpdateContent()
        return
    end
    
    local window = CreateFrame("Frame", "PVPHUBHiddenCharsWindow", UIParent, "BackdropTemplate")
    window:SetSize(400, 325)
    window:SetPoint("CENTER")
    window:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true,
        tileSize = 16,
        edgeSize = 16,
        insets = { left = 8, right = 8, top = 8, bottom = 8 }
    })
    window:SetBackdropColor(0.1, 0.1, 0.1, 0.9)
    window:SetBackdropBorderColor(0.4, 0.4, 0.4, 1)
    window:SetFrameStrata("DIALOG")
    window:SetMovable(true)
    window:EnableMouse(true)
    window:RegisterForDrag("LeftButton")
    window:SetClampedToScreen(true)
    window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    
    -- Title
    local title = window:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOP", window, "TOP", 0, -15)
    title:SetText("Hidden Characters")
    title:SetTextColor(1, 0.8, 0, 1)

    -- Note: hiding a character isn't just a display filter — it also drops
    -- that character out of the Season tab's totals (games played, win rate,
    -- highest rating, etc.), since GetStatsCharacterList skips hidden
    -- characters entirely. Called out here so it's not a surprise later.
    local note = window:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    note:SetPoint("TOP", window, "TOP", 0, -35)
    note:SetWidth(360)
    note:SetJustifyH("CENTER")
    note:SetWordWrap(true)
    note:SetText("Hiding a character also excludes it from the Season tab's totals, not just this list.")
    note:SetTextColor(0.65, 0.65, 0.65, 1)

    -- Close button
    local closeBtn = CreateFrame("Button", nil, window, "UIPanelCloseButton")
    closeBtn:SetPoint("TOPRIGHT", window, "TOPRIGHT", -5, -5)
    closeBtn:SetScript("OnClick", function() window:Hide() end)

    -- Scroll frame
    local scrollFrame = CreateFrame("ScrollFrame", nil, window, "ScrollFrameTemplate")
    PVPHUB.EnableSmoothScroll(scrollFrame, 40)
    scrollFrame:SetPoint("TOPLEFT", window, "TOPLEFT", 20, -75)
    scrollFrame:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -40, 50)
    PVPHUB._ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS)
    
    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollFrame:SetScrollChild(scrollChild)
    scrollChild:SetSize(340, 200)
    
    -- No characters message
    local noCharsMessage = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    noCharsMessage:SetPoint("CENTER", scrollChild, "CENTER", 0, 0)
    noCharsMessage:SetText("No characters are currently hidden.")
    noCharsMessage:SetTextColor(0.7, 0.7, 0.7, 1)
    
    -- Unhide All button
    local unhideAllBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    unhideAllBtn:SetSize(120, 25)
    unhideAllBtn:SetPoint("BOTTOMLEFT", window, "BOTTOMLEFT", 20, 15)
    unhideAllBtn:SetText("Unhide All")
    unhideAllBtn:SetScript("OnClick", function()
        PVPHUB_SETTINGS.hiddenCharacters = {}
        hiddenCharSet = {}
        PVPHubPrint("|cff00ff00[PVPHUB]|r All characters are now visible again.")
        
        -- Force immediate UI refresh
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        if PVPHUB.compactWindow and PVPHUB.UpdateCompactWindow then
            PVPHUB:UpdateCompactWindow()
        end
        
        window.UpdateContent()
    end)
    
    -- Unhide Current Character button (special case for when current char is hidden)
    local unhideCurrentBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    unhideCurrentBtn:SetSize(160, 25)
    unhideCurrentBtn:SetPoint("BOTTOMRIGHT", window, "BOTTOMRIGHT", -20, 15)
    unhideCurrentBtn:SetText("Unhide Current Character")
    unhideCurrentBtn:SetScript("OnClick", function()
        local currentChar = GetFullName()
        if IsCharacterHidden(currentChar) then
            UnhideCharacter(currentChar)
            window.UpdateContent()
        end
    end)
    -- Close button
    local closeBottomBtn = CreateFrame("Button", nil, window, "UIPanelButtonTemplate")
    closeBottomBtn:SetSize(80, 25)
    closeBottomBtn:SetPoint("BOTTOM", window, "BOTTOM", 0, 15) -- Centered at bottom
    closeBottomBtn:SetText("Close")
    closeBottomBtn:SetScript("OnClick", function() window:Hide() end)
    
    -- Update content function
    function window.UpdateContent()
        -- Clear existing buttons
        if window.unhideButtons then
            for _, btn in ipairs(window.unhideButtons) do
                btn:Hide()
                btn:SetParent(nil)
            end
        end
        window.unhideButtons = {}
        
        local hiddenChars = GetHiddenCharactersList()
        local currentChar = GetFullName()
        local isCurrentCharHidden = IsCharacterHidden(currentChar)
        
        -- Show/hide the "Unhide Current Character" button based on whether current char is hidden
        if isCurrentCharHidden then
            unhideCurrentBtn:Show()
        else
            unhideCurrentBtn:Hide()
        end
        
        if #hiddenChars == 0 then
            noCharsMessage:Show()
            unhideAllBtn:Hide()
            unhideCurrentBtn:Hide()
            scrollChild:SetHeight(200)
            noCharsMessage:SetText("No characters are currently hidden.\n\nRight-click a character row in the\nmain window to hide them.")
            noCharsMessage:SetTextColor(0.6, 0.6, 0.6, 1)
        else
            noCharsMessage:Hide()
            unhideAllBtn:Show()
            
            -- Ensure current character appears in the list if it's hidden
            local displayList = {}
            for _, charKey in ipairs(hiddenChars) do
                table.insert(displayList, charKey)
            end
            
            -- Add current character to display list if it's hidden but not already in the list
            if isCurrentCharHidden then
                local currentCharInList = false
                for _, charKey in ipairs(displayList) do
                    if charKey == currentChar then
                        currentCharInList = true
                        break
                    end
                end
                if not currentCharInList then
                    table.insert(displayList, 1, currentChar) -- Add at the top
                end
            end
            
            local yOffset = 0
            for i, charKey in ipairs(displayList) do
                -- Get character data for class color and spec icon
                local charData = PVPHUB_DB[charKey] or {}
                local class = charData.class or "PRIEST"
                local specID = charData.specID or charData.lastActiveSpecID
                
                -- Get class color
                local color = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
                local classColorStr = color.colorStr or "ffffffff"
                
                -- Get spec icon
                local specIcon = ""
                if specID then
                    local _si = GetCachedSpecInfo(specID)
                    if _si and _si.icon then
                        specIcon = "|T" .. _si.icon .. ":16|t "
                    end
                end
                
                -- Character name with class color and spec icon
                local charText = scrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                charText:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 10, -yOffset)
                charText:SetText(specIcon .. "|c" .. classColorStr .. charKey .. "|r")
                
                -- Unhide button
                local unhideBtn = CreateFrame("Button", nil, scrollChild, "UIPanelButtonTemplate")
                unhideBtn:SetSize(70, 22)
                unhideBtn:SetPoint("TOPRIGHT", scrollChild, "TOPRIGHT", -10, -yOffset + 2)
                unhideBtn:SetText("Unhide")
                unhideBtn:SetScript("OnClick", function()
                    UnhideCharacter(charKey)
                    window.UpdateContent()
                end)
                table.insert(window.unhideButtons, charText)
                table.insert(window.unhideButtons, unhideBtn)
                
                yOffset = yOffset + 30
            end
            
            scrollChild:SetHeight(math.max(200, yOffset))
        end
        -- Rows are rebuilt every time, so their buttons get skinned here
        if PVPHUB.UI then PVPHUB.UI.SkinDescendants(window) end
    end

    if PVPHUB.UI then
        PVPHUB.UI.SkinWindow(window)
        PVPHUB.UI.SkinCloseButton(closeBtn)
    end
    -- Initial content update
    window.UpdateContent()

    PVPHUB.hiddenCharsWindow = window
    window:Show()
end

-- Utility Functions
local function GetCurrentTheme()
    local selectedTheme = PVPHUB_SETTINGS.colorTheme or "BLUE"
    
    -- If CLASS theme is selected, generate it dynamically based on player's class
    if selectedTheme == "CLASS" then
        local _, playerClass = UnitClass("player")
        local classColor = RAID_CLASS_COLORS[playerClass]
        
        if classColor then
            local r, g, b = classColor.r, classColor.g, classColor.b
            
            -- Generate a complete theme based on the class color
            return {
                WINDOW_BG = {r * 0.15, g * 0.15, b * 0.15, 0.95},
                WINDOW_BORDER = {r * 0.6, g * 0.6, b * 0.6, 1},
                WINDOW_GLOW = {r * 0.8, g * 0.8, b * 0.8, 0.3},
                TITLE_COLOR = {r * 1.2, g * 1.2, b * 1.2, 1},
                SCALE_BUTTON_BG = {r * 0.4, g * 0.4, b * 0.4, 0.8},
                SCALE_BUTTON_SELECTED = {r, g, b, 1},
                SCALE_BUTTON_HOVER = {r * 0.7, g * 0.7, b * 0.7, 1},
                HEADER_COLOR = {1, 0.85, 0.9, 1},
                SUMMARY_TEXT = {1, 0.8, 0.9, 0.9},
                CURRENT_CHAR_BG = {r * 0.5, g * 0.5, b * 0.5, 0.12},
                CURRENT_CHAR_BORDER = {r * 0.8, g * 0.8, b * 0.8, 0.6},
                SELECTED_CHAR_BG = {r * 0.7, g * 0.7, b * 0.7, 0.15},
                ALTERNATING_ROW_BG = {r * 0.3, g * 0.3, b * 0.3, 0.35},
                HOVER_BG = {1, 1, 1, 0.12},
                COMPACT_BG = {r * 0.15, g * 0.15, b * 0.15, 0.3},
                COMPACT_BORDER = {r * 0.6, g * 0.6, b * 0.6, 0.4},
                SETTINGS_BG = {r * 0.2, g * 0.2, b * 0.2, 0.95},
                SETTINGS_BORDER = {r * 0.65, g * 0.65, b * 0.65, 1},
                ACCENT_LINE = {r * 0.9, g * 0.9, b * 0.9, 0.6},
                HEADER_LINE = {r * 0.7, g * 0.7, b * 0.7, 0.5},
                SUMMARY_LINE = {r * 0.6, g * 0.6, b * 0.6, 0.4},
                TAB_ACTIVE_BG = {r * 0.5, g * 0.5, b * 0.5, 0.9},
                TAB_ACTIVE_BORDER = {r * 1.2, g * 1.2, b * 1.2, 1},
                TAB_INACTIVE_BG = {r * 0.2, g * 0.2, b * 0.2, 0.85},
                TAB_INACTIVE_BORDER = {r * 0.4, g * 0.4, b * 0.4, 0.8},
                TAB_HOVER_BG = {r * 0.35, g * 0.35, b * 0.35, 0.8}
            }
        end
    end
    
    -- Migrate old "UNIVERSE" saved value to the new "MIDNIGHT" key
    if selectedTheme == "UNIVERSE" then
        if PVPHUB_SETTINGS then PVPHUB_SETTINGS.colorTheme = "MIDNIGHT" end
        selectedTheme = "MIDNIGHT"
    end
    -- Migrate removed themes (CUSTOM, GLASS, GREEN) to BLUE
    if selectedTheme == "CUSTOM" or selectedTheme == "GLASS" or selectedTheme == "GREEN" then
        if PVPHUB_SETTINGS then PVPHUB_SETTINGS.colorTheme = "BLUE" end
        selectedTheme = "BLUE"
    end
    return COLOR_THEMES[selectedTheme] or COLOR_THEMES.BLUE
end

-- Sets the window background color/alpha for the active theme. Themes that
-- define WINDOW_BG_TOP (e.g. Aurora) render as a top-to-bottom gradient;
-- all others fall back to the flat WINDOW_BG color, scaled to the same
-- alpha every existing caller already computes for a plain SetVertexColor.
local function ApplyWindowBGColor(frame, alpha)
    if not frame or not frame.bgTex then return end
    local colors = UI_CONSTANTS.COLORS
    local bg = colors.WINDOW_BG
    local top = colors.WINDOW_BG_TOP
    if top then
        local ratio = bg[4] > 0 and (alpha / bg[4]) or 0
        local topAlpha = (top[4] or bg[4]) * ratio
        frame.bgTex:SetGradient("VERTICAL",
            CreateColor(top[1], top[2], top[3], topAlpha),
            CreateColor(bg[1], bg[2], bg[3], alpha))
    else
        frame.bgTex:SetVertexColor(bg[1], bg[2], bg[3], alpha)
    end
    -- The main window's background fades into its tabs (modules/ui_kit.lua)
    frame.bgAlpha = alpha
    if frame.tabRail then frame.tabRail:PaintFill() end
end
PVPHUB._ApplyWindowBGColor = ApplyWindowBGColor   -- small windows (modules/ui_kit.lua)

-- Rounded corners for the main window's background, border ring and glow.
-- Each shape gets small corner masks of a fixed size, so its corners are
-- true circles with a crisp edge however big the window is. (This used to
-- be one 2048x1024 mask stretched over the whole window, which made the
-- corners elliptical, feathered them over ~5 px and left the border ring
-- uneven.) Outside its own square a corner mask is white (CLAMPTOWHITE), so
-- each one only cuts its own corner. Masks must sit on the same frame as
-- the texture they cut.
--
-- The client didn't apply a fourth mask to one texture (the bottom-right
-- corner stayed square), so a shape is a top and a bottom half meeting in
-- the middle, each cut by its own two corners. It behaves like a single
-- texture for the calls made on it: SetVertexColor, SetGradient, Show, Hide.
PVPHUB.WINDOW_CORNER_RADIUS = 32
do
    local CORNER_FILE = "Interface\\AddOns\\PVPHUB\\media\\window_corner_"

    -- Masks come in 16, 32 and 64 pixels; each corner uses the one closest
    -- to its size on screen. Masks aren't smoothed when drawn much smaller
    -- than they are, so a 64 pixel mask on a switch's 8 unit corner came
    -- out stepped.
    -- Textures and their masks are drawn without pixel snapping, so they
    -- line up exactly. Snapped, a texture sitting between two pixels (a
    -- sliding switch knob always does) could shift a pixel against its
    -- masks; its outer row then fell outside the mask, where CLAMPTOWHITE
    -- counts as visible, and showed as a thin line along the edge.
    local function NoSnap(region)
        if region.SetSnapToPixelGrid then
            region:SetSnapToPixelGrid(false)
            region:SetTexelSnappingBias(0)
        end
    end

    local function CornerMask(frame, point, suffix, sx, sy, outset, radius)
        local size = (radius <= 10 and "_16") or (radius <= 24 and "_32") or ""
        local mask = frame:CreateMaskTexture()
        mask:SetTexture(CORNER_FILE .. suffix .. size, "CLAMPTOWHITE", "CLAMPTOWHITE")
        mask:SetSize(radius, radius)
        mask:SetPoint(point, frame, point, sx * outset, sy * outset)
        NoSnap(mask)
        return mask
    end

    local Shape = {}
    Shape.__index = Shape

    function Shape:SetVertexColor(r, g, b, a)
        self.top:SetVertexColor(r, g, b, a)
        self.bottom:SetVertexColor(r, g, b, a)
    end

    -- A vertical gradient (minColor at the bottom) is split at its midpoint
    -- color, so the two halves add up to one smooth gradient.
    function Shape:SetGradient(orientation, minColor, maxColor)
        if orientation ~= "VERTICAL" then
            self.top:SetGradient(orientation, minColor, maxColor)
            self.bottom:SetGradient(orientation, minColor, maxColor)
            return
        end
        local r1, g1, b1, a1 = minColor:GetRGBA()
        local r2, g2, b2, a2 = maxColor:GetRGBA()
        local mid = CreateColor((r1 + r2) / 2, (g1 + g2) / 2, (b1 + b2) / 2, (a1 + a2) / 2)
        self.bottom:SetGradient("VERTICAL", minColor, mid)
        self.top:SetGradient("VERTICAL", mid, maxColor)
    end

    function Shape:Show() self.top:Show(); self.bottom:Show() end
    function Shape:Hide() self.top:Hide(); self.bottom:Hide() end
    function Shape:SetShown(shown) self.top:SetShown(shown); self.bottom:SetShown(shown) end

    -- Rounds (on = true) or squares the shape's corners.
    function Shape:SetRounded(on)
        on = on and true or false
        if self.rounded == on then return end
        self.rounded = on
        for _, part in ipairs(self.parts) do
            for _, mask in ipairs(part.masks) do
                if on then part.tex:AddMaskTexture(mask) else part.tex:RemoveMaskTexture(mask) end
            end
        end
    end

    -- A rounded rectangle filling `frame`, grown by `outset` on every side.
    -- Starts square; call SetRounded(true) to round it.
    function PVPHUB.CreateRoundedShape(frame, layer, subLevel, outset, radius)
        local top = frame:CreateTexture(nil, layer, nil, subLevel)
        top:SetColorTexture(1, 1, 1, 1)
        top:SetPoint("TOPLEFT",     frame, "TOPLEFT", -outset, outset)
        top:SetPoint("BOTTOMRIGHT", frame, "RIGHT",    outset, 0)
        local bottom = frame:CreateTexture(nil, layer, nil, subLevel)
        bottom:SetColorTexture(1, 1, 1, 1)
        bottom:SetPoint("TOPLEFT",     frame, "LEFT",        -outset, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT",  outset, -outset)
        NoSnap(top)
        NoSnap(bottom)
        local shape = setmetatable({ top = top, bottom = bottom, rounded = false }, Shape)
        shape.parts = {
            { tex = top, masks = {
                CornerMask(frame, "TOPLEFT",  "tl", -1, 1, outset, radius),
                CornerMask(frame, "TOPRIGHT", "tr",  1, 1, outset, radius) } },
            { tex = bottom, masks = {
                CornerMask(frame, "BOTTOMLEFT",  "bl", -1, -1, outset, radius),
                CornerMask(frame, "BOTTOMRIGHT", "br",  1, -1, outset, radius) } },
        }
        return shape
    end
end

-- Shows or hides the main window's soft ambient edge glow AND its thin
-- border ring based on the "Window Glow" appearance setting (defaults to
-- on). Both are separate textures (glowLayers = blurred layers, borderTex =
-- the crisp low-opacity outline) but read as one "glow" effect to the user,
-- so one setting controls both.
local function ApplyWindowGlowVisibility(frame)
    if not frame then return end
    local show = not (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.showGlow == false)
    if frame.glowLayers then
        for _, tex in ipairs(frame.glowLayers) do
            if show then tex:Show() else tex:Hide() end
        end
    end
    if frame.borderTex then
        if show then frame.borderTex:Show() else frame.borderTex:Hide() end
    end
    if frame.tabRail then frame.tabRail:Paint() end
end

local function ApplyTheme()
    UI_CONSTANTS.COLORS = GetCurrentTheme()
    -- Expose resolved colors on the global PVPHUB table so modules loaded
    -- before core (e.g. queue_timer.lua) can read them without needing
    -- access to the local UI_CONSTANTS or COLOR_THEMES variables.
    PVPHUB.currentColors = UI_CONSTANTS.COLORS
    -- Re-theme queue timer widget if it exists
    if PVPHUB.QueueTimer then
        PVPHUB.QueueTimer:ApplyTheme()
    end
    if PVPHUB.Themes then
        PVPHUB.Themes:UpdateAllWindows()
    end
    -- Re-theme the streamer/compact overlay and its settings window too —
    -- UpdateAllWindows only touches the main window, so without this a theme
    -- change silently didn't apply to either until the next /reload.
    if PVPHUB.RefreshCompactTheme then
        PVPHUB:RefreshCompactTheme()
    end
    -- The List/Cards switch and the modern controls take the accent color
    -- (modules/cards.lua, modules/ui_kit.lua)
    if PVPHUB.Cards and PVPHUB.window and PVPHUB.window.viewToggle then
        PVPHUB.Cards.PaintToggle(PVPHUB.window.viewToggle, true)
    end
    if PVPHUB.UI then PVPHUB.UI.RefreshTheme() end
end

-- Function to apply modern styling to dropdowns
local function RefreshDropdownColors(dropdown)
    if not dropdown or not dropdown._pvpBg then return end
    local colors = (UI_CONSTANTS and UI_CONSTANTS.COLORS) or {}
    local r  = (colors.WINDOW_BG and colors.WINDOW_BG[1] or 0.05) * 1.7
    local g  = (colors.WINDOW_BG and colors.WINDOW_BG[2] or 0.05) * 1.7
    local bv = (colors.WINDOW_BG and colors.WINDOW_BG[3] or 0.08) * 2.0
    dropdown._pvpBg:SetVertexColor(r, g, bv, 0.88)
    if dropdown._pvpBorders then
        local bclr = colors.WINDOW_BORDER or {0.30, 0.30, 0.38, 1}
        local ba = (bclr[4] or 1) * 0.55
        for _, borderTex in ipairs(dropdown._pvpBorders) do
            borderTex:SetVertexColor(bclr[1], bclr[2], bclr[3], ba)
        end
    end
    local text = dropdown.Text or _G[(dropdown:GetName() or "").."Text"]
    if text and colors.HEADER_COLOR then
        text:SetTextColor(unpack(colors.HEADER_COLOR))
    end
end

local function ApplyModernDropdownStyling(dropdown)
    if not dropdown then return end
    -- ElvUI skins all dropdowns itself; let it handle them to avoid conflicts
    if ElvUI then return end

    -- Hide WoW chrome textures (Left/Middle/Right parchment)
    for _, n in ipairs({ "Left", "Middle", "Right" }) do
        local t = dropdown[n] or _G[(dropdown:GetName() or "")..n]
        if t then t:SetAlpha(0) end
    end

    -- Inset constants matching UIDropDownMenu geometry:
    -- Left texture is 25px; bg starts at 22px from frame left so it never bleeds.
    local L, R, T, B = 22, -2, -5, 5

    -- Resize the existing DropDownToggleButton to fill the entire visible area,
    -- so the whole button surface is clickable without an extra overlay frame.
    -- What a click opens is set separately (PVPHUB.AttachModernMenu, or the
    -- font picker's own popup).
    local btn = dropdown.Button or _G[(dropdown:GetName() or "").."Button"]
    if btn and not btn._pvpResized then
        btn._pvpResized = true
        if btn:GetNormalTexture()    then btn:GetNormalTexture():SetAlpha(0)    end
        if btn:GetPushedTexture()    then btn:GetPushedTexture():SetAlpha(0)    end
        if btn:GetHighlightTexture() then btn:GetHighlightTexture():SetAlpha(0) end
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT",     dropdown, "TOPLEFT",     L,  T)
        btn:SetPoint("BOTTOMRIGHT", dropdown, "BOTTOMRIGHT", R,  B)
        -- "v" arrow on the right side of the button
        local ar = btn:CreateFontString(nil, "OVERLAY")
        RegisterTrackedFont(ar, 9, "OUTLINE")
        ar:SetPoint("RIGHT", btn, "RIGHT", -6, 0)
        ar:SetTextColor(0.50, 0.50, 0.58)
        ar:SetText(CreateAtlasMarkup("auctionhouse-ui-sortarrow", 8, 8))
        btn._pvpArrow = ar
    end

    -- Flat background + 1 px themed border
    if not dropdown._pvpBg then
        local colors = (UI_CONSTANTS and UI_CONSTANTS.COLORS) or {}
        local bg = dropdown:CreateTexture(nil, "BACKGROUND")
        bg:SetTexture("Interface\\Buttons\\WHITE8x8")
        bg:SetPoint("TOPLEFT",     dropdown, "TOPLEFT",     L, T)
        bg:SetPoint("BOTTOMRIGHT", dropdown, "BOTTOMRIGHT", R, B)
        local r  = (colors.WINDOW_BG and colors.WINDOW_BG[1] or 0.05) * 1.7
        local g  = (colors.WINDOW_BG and colors.WINDOW_BG[2] or 0.05) * 1.7
        local bv = (colors.WINDOW_BG and colors.WINDOW_BG[3] or 0.08) * 2.0
        bg:SetVertexColor(r, g, bv, 0.88)
        dropdown._pvpBg = bg

        local bclr = colors.WINDOW_BORDER or {0.30, 0.30, 0.38, 1}
        local ba = (bclr[4] or 1) * 0.55
        local function mkBorderLine(p1, p2, isH)
            local l = dropdown:CreateTexture(nil, "BORDER")
            l:SetTexture("Interface\\Buttons\\WHITE8x8")
            l:SetVertexColor(bclr[1], bclr[2], bclr[3], ba)
            if isH then l:SetHeight(1) else l:SetWidth(1) end
            return l
        end
        local tl = mkBorderLine("TOPLEFT",    "TOPRIGHT",    true)
        tl:SetPoint("TOPLEFT",    dropdown, "TOPLEFT",    L, T); tl:SetPoint("TOPRIGHT",    dropdown, "TOPRIGHT",    R, T)
        local bl = mkBorderLine("BOTTOMLEFT", "BOTTOMRIGHT", true)
        bl:SetPoint("BOTTOMLEFT", dropdown, "BOTTOMLEFT", L, B); bl:SetPoint("BOTTOMRIGHT", dropdown, "BOTTOMRIGHT", R, B)
        local ll = mkBorderLine("TOPLEFT",    "BOTTOMLEFT",  false)
        ll:SetPoint("TOPLEFT",    dropdown, "TOPLEFT",    L, T); ll:SetPoint("BOTTOMLEFT",  dropdown, "BOTTOMLEFT",  L, B)
        local rl = mkBorderLine("TOPRIGHT",   "BOTTOMRIGHT", false)
        rl:SetPoint("TOPRIGHT",   dropdown, "TOPRIGHT",   R, T); rl:SetPoint("BOTTOMRIGHT", dropdown, "BOTTOMRIGHT", R, B)
        dropdown._pvpBorders = { tl, bl, ll, rl }
    end

    -- Text: left-aligned, repositioned inside the bg (color applied via RefreshDropdownColors)
    local text = dropdown.Text or _G[(dropdown:GetName() or "").."Text"]
    if text and not text._pvpAnchored then
        text._pvpAnchored = true
        text:ClearAllPoints()
        text:SetPoint("LEFT",  dropdown, "LEFT",  L + 5, 0)
        text:SetPoint("RIGHT", dropdown, "RIGHT", R - 16, 0)
        text:SetJustifyH("LEFT")
        RegisterTrackedFont(text, 11, "OUTLINE")
    end

    -- Apply current theme colors (runs every call so they stay in sync)
    RefreshDropdownColors(dropdown)
end

-- "NEW" tags for settings added in a release. A tag shows only while the
-- installed version's major.minor is NEW_BADGE_VERSION, and only until the
-- user has opened the setting it marks (MarkNewBadgeSeen). A tag standing
-- for several keys (a section header) hides once all of them are seen.
-- 7.0: 6.7 never reached CurseForge, so its Queue Timer tags show in 7.0;
-- 7.1 (hotfix) and 7.2 (no new options) keep 7.0's tags.
PVPHUB.NEW_BADGE_VERSION = "7.2"
do
    local badges = {} -- every tag created, so seeing one updates the others

    local function IsBadgeRelease(version)
        local v = C_AddOns.GetAddOnMetadata("PVPHUB", "Version") or ""
        return v:match("^(%d+%.%d+)") == (version or PVPHUB.NEW_BADGE_VERSION)
    end

    local function Refresh(badge)
        local seen = PVPHUB_SETTINGS and PVPHUB_SETTINGS.newBadgesSeen or {}
        -- Without keys a tag isn't tied to anything being seen: it stays for
        -- its whole release
        local unseen = #badge.keys == 0
        for _, key in ipairs(badge.keys) do
            if not seen[key] then unseen = true end
        end
        local show = unseen and IsBadgeRelease(badge.version)
        badge:SetShown(show)
        if not show then
            badge.blink:Stop()
        elseif not badge.blink:IsPlaying() then
            badge.blink:Play()
        end
    end

    -- Creates a small, softly blinking "NEW" tag on `parent`. `keys` is the
    -- key (or list of keys) of the setting(s) it marks; the caller anchors it.
    -- 7.0: `version` ("7.0") ties a tag to that release instead of
    -- NEW_BADGE_VERSION; with no keys it stays for the whole release.
    function PVPHUB.CreateNewBadge(parent, keys, version)
        local badge = CreateFrame("Frame", nil, parent, "BackdropTemplate")
        badge.keys = (type(keys) == "table") and keys or { keys }
        badge.version = version
        badge:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8",
                            edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
        badge:SetBackdropColor(1, 0.80, 0.10, 0.95)
        badge:SetBackdropBorderColor(1, 0.92, 0.55, 1)

        local text = badge:CreateFontString(nil, "OVERLAY")
        RegisterTrackedFont(text, 9, "")
        text:SetPoint("CENTER", badge, "CENTER", 0, 0)
        text:SetTextColor(0.15, 0.09, 0, 1)
        text:SetText("NEW")
        badge:SetSize(30, 13)

        local blink = badge:CreateAnimationGroup()
        blink:SetLooping("BOUNCE")
        local fade = blink:CreateAnimation("Alpha")
        fade:SetFromAlpha(1)
        fade:SetToAlpha(0.35)
        fade:SetDuration(0.8)
        fade:SetSmoothing("IN_OUT")
        badge.blink = blink
        -- (Re)start whenever the settings panel or section makes it visible
        badge:SetScript("OnShow", function(self) self.blink:Play() end)

        badges[#badges + 1] = badge
        Refresh(badge)
        return badge
    end

    function PVPHUB.MarkNewBadgeSeen(key)
        PVPHUB_SETTINGS.newBadgesSeen = PVPHUB_SETTINGS.newBadgesSeen or {}
        if PVPHUB_SETTINGS.newBadgesSeen[key] then return end
        PVPHUB_SETTINGS.newBadgesSeen[key] = true
        for _, badge in ipairs(badges) do Refresh(badge) end
    end
end

-- Drop-in replacement for Blizzard's UIFrameFadeIn/UIFrameFadeOut (same
-- frame/duration/fromAlpha/toAlpha signature). Blizzard's version registers
-- the frame into a shared fade-processing table driven by one global
-- OnUpdate loop in FrameUtil.lua that also fades unrelated Blizzard frames
-- (e.g. chat frame tabs). Calling it from addon code taints that shared
-- loop, and when it later touches a protected "secret" value elsewhere in
-- the same pass, WoW throws "arithmetic on a secret number value, while
-- execution tainted by 'PVPHUB'" even though we never touched that frame.
-- Doing the tween ourselves keeps PVPHUB out of Blizzard's shared fade table.
function PVPHUB_SimpleFade(frame, duration, fromAlpha, toAlpha)
    if not frame then return end
    if not frame._pvphubFadeDriver then
        frame._pvphubFadeDriver = CreateFrame("Frame")
    end
    local driver = frame._pvphubFadeDriver
    local elapsedTotal = 0
    driver:SetScript("OnUpdate", function(self, elapsed)
        elapsedTotal = elapsedTotal + elapsed
        local progress = duration > 0 and math.min(elapsedTotal / duration, 1) or 1
        frame:SetAlpha(fromAlpha + (toAlpha - fromAlpha) * progress)
        if progress >= 1 then
            self:SetScript("OnUpdate", nil)
        end
    end)
end

-- Shared scrollbar position/length for the Characters, Season, and Settings
-- tabs, anchored to the main window frame (not each tab's own scroll frame)
-- so all three land in the exact same spot regardless of that tab's own
-- content margins. Values tuned against the Season tab's layout: topY
-- clears its personalized headline text, bottomY/x keep the bar clear of
-- card borders while sitting out in the window's own right-edge margin.
local function PVPHUB_SCROLLBAR_NUDGE(windowFrame)
    return { relativeTo = windowFrame, x = -15, topY = -123, bottomY = 71 }
end
PVPHUB._SCROLLBAR_NUDGE = PVPHUB_SCROLLBAR_NUDGE   -- Season tab (modules/season_tab.lua)

-- Function to apply modern TWW scrollbar styling with theme integration
local function ApplyModernScrollbarStyling(scrollFrame, themeColors, nudge)
    if not scrollFrame or not scrollFrame.ScrollBar then return end

    local scrollBar = scrollFrame.ScrollBar
    local colors = themeColors or UI_CONSTANTS.COLORS

    -- Optional positional nudge, used to give every tab's scrollbar the same
    -- on-screen position/length. nudge.relativeTo lets the anchor be the
    -- main window frame itself (rather than each tab's own scroll frame, which
    -- differs in top/bottom margins per tab), so all three tabs' bars land in
    -- the exact same spot regardless of that tab's own content layout.
    if nudge then
        local anchor = nudge.relativeTo or scrollFrame
        scrollBar:ClearAllPoints()
        scrollBar:SetPoint("TOP", anchor, "TOPRIGHT", nudge.x or 0, nudge.topY or 0)
        scrollBar:SetPoint("BOTTOM", anchor, "BOTTOMRIGHT", nudge.x or 0, nudge.bottomY or 0)
    end
    
    -- TWW ScrollFrameTemplate has different structure - work with the actual elements
    -- Theme-aware track styling (TWW track elements)
    if scrollBar.Track then
        -- TWW track has Begin, Middle, End textures instead of SetColorTexture
        if scrollBar.Track.Begin then
            local bg = colors.WINDOW_BG
            scrollBar.Track.Begin:SetVertexColor(bg[1] * 0.6, bg[2] * 0.6, bg[3] * 0.6, bg[4])
        end
        if scrollBar.Track.Middle then
            local bg = colors.WINDOW_BG
            scrollBar.Track.Middle:SetVertexColor(bg[1] * 0.6, bg[2] * 0.6, bg[3] * 0.6, bg[4])
        end
        if scrollBar.Track.End then
            local bg = colors.WINDOW_BG
            scrollBar.Track.End:SetVertexColor(bg[1] * 0.6, bg[2] * 0.6, bg[3] * 0.6, bg[4])
        end
    end
    
    -- Theme-aware thumb styling (TWW thumb button)
    if scrollBar.Thumb then
        local border = colors.WINDOW_BORDER
        -- TWW thumb is a button with textures
        if scrollBar.Thumb:GetNormalTexture() then
            scrollBar.Thumb:GetNormalTexture():SetVertexColor(border[1] * 0.9, border[2] * 0.9, border[3] * 0.9, 0.9)
        end
        if scrollBar.Thumb:GetHighlightTexture() then
            scrollBar.Thumb:GetHighlightTexture():SetVertexColor(border[1] * 1.2, border[2] * 1.2, border[3] * 1.2, 0.8)
        end
    end
    
    -- Theme-aware scroll buttons (TWW uses Back/Forward instead of ScrollUp/ScrollDown)
    if scrollBar.Back then
        local accent = colors.SCALE_BUTTON_BG
        if scrollBar.Back:GetNormalTexture() then
            scrollBar.Back:GetNormalTexture():SetVertexColor(accent[1], accent[2], accent[3], accent[4])
        end
        if scrollBar.Back:GetHighlightTexture() then
            scrollBar.Back:GetHighlightTexture():SetVertexColor(accent[1] * 1.5, accent[2] * 1.5, accent[3] * 1.5, 0.6)
        end
    end
    if scrollBar.Forward then
        local accent = colors.SCALE_BUTTON_BG
        if scrollBar.Forward:GetNormalTexture() then
            scrollBar.Forward:GetNormalTexture():SetVertexColor(accent[1], accent[2], accent[3], accent[4])
        end
        if scrollBar.Forward:GetHighlightTexture() then
            scrollBar.Forward:GetHighlightTexture():SetVertexColor(accent[1] * 1.5, accent[2] * 1.5, accent[3] * 1.5, 0.6)
        end
    end

    -- Auto-fade: leave the scrollbar in its normal (small, fixed) lane
    -- rather than overlaying content, but fade it to a faint idle state and
    -- back to full opacity on hover/drag, so it's unobtrusive without
    -- covering anything. Guarded so re-styling an already-set-up scrollbar
    -- doesn't stack duplicate OnEnter/OnLeave hooks.
    if not scrollBar._pvphubOverlayApplied then
        scrollBar._pvphubOverlayApplied = true
        scrollFrame:EnableMouse(true) -- ensures OnEnter/OnLeave fire for the fade, regardless of the template's own default
        scrollBar:SetFrameStrata("HIGH")

        local IDLE_ALPHA, ACTIVE_ALPHA = 0.15, 1.0
        scrollBar:SetAlpha(IDLE_ALPHA)

        local fadeOutTimer
        local function FadeIn()
            if fadeOutTimer then fadeOutTimer:Cancel(); fadeOutTimer = nil end
            PVPHUB_SimpleFade(scrollBar, 0.15, scrollBar:GetAlpha(), ACTIVE_ALPHA)
        end
        local function FadeOutSoon()
            if fadeOutTimer then fadeOutTimer:Cancel() end
            fadeOutTimer = C_Timer.NewTimer(0.6, function()
                fadeOutTimer = nil
                -- Dragging the thumb on a bar this thin easily drifts the
                -- cursor a few pixels off its hit-region, firing OnLeave
                -- even though the drag is still active — check the actual
                -- mouse-button state (not just "did the cursor leave") so a
                -- mid-drag OnLeave doesn't fade the bar out from under the
                -- user. Re-check shortly instead of fading while still held.
                if IsMouseButtonDown("LeftButton") then
                    FadeOutSoon()
                    return
                end
                PVPHUB_SimpleFade(scrollBar, 0.4, scrollBar:GetAlpha(), IDLE_ALPHA)
            end)
        end

        scrollFrame:HookScript("OnEnter", FadeIn)
        scrollFrame:HookScript("OnLeave", FadeOutSoon)
        scrollBar:HookScript("OnEnter", FadeIn)
        scrollBar:HookScript("OnLeave", FadeOutSoon)
        -- No OnValueChanged hook: newer clients' ScrollBar (MinimalScrollBar,
        -- event-driven) isn't a Slider and doesn't support that script type
        -- at all — hover/drag on the bar itself (below) already covers
        -- programmatic scroll changes in practice, since the mouse has to be
        -- over the bar or track to drive one.
        if scrollBar.Thumb then
            scrollBar.Thumb:HookScript("OnMouseDown", FadeIn)
            scrollBar.Thumb:HookScript("OnMouseUp", FadeOutSoon)
        end
    end
end
-- For the small windows defined above this (Manage Groups, Backups, Hidden
-- Characters), which can't see this local
PVPHUB._ApplyModernScrollbarStyling = ApplyModernScrollbarStyling

-- ============================================================
-- Reusable collapsible card widget
-- Shared building block for any scrollable settings-style panel (main
-- Settings tab, Stats tab, Streamer Mode settings): a colored gradient
-- header with icon/title/expand-arrow, and a backdrop body with a left
-- accent stripe that shows/hides on click. Extracted so a third caller
-- doesn't need its own near-duplicate copy of this pattern.
--
-- sectionsTable: the caller's own persistence table (e.g.
--   PVPHUB_SETTINGS.settingsSections) — expand/collapse state is stored at
--   sectionsTable[key], so each caller keeps its own persistence key.
-- onToggle: optional callback fired after the click toggles expanded state,
--   for the caller to re-stack its own list of cards (see
--   PVPHUB_RecalcCardPositions below).
-- Returns a sectionData table: { key, header, content, titleText, arrowText,
--   colorRGB, expanded, contentHeight }. The caller builds its own controls
--   as children of sectionData.content, then sets sectionData.contentHeight
--   to the actual height needed before the first reposition pass.
function PVPHUB_CreateCollapsibleCard(parent, sectionsTable, key, title, colorRGB, iconPath, onToggle)
    local expanded = (sectionsTable[key] ~= false)

    local header = CreateFrame("Button", nil, parent, "BackdropTemplate")
    header:SetHeight(28)
    header:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = false, tileSize = 16, edgeSize = 8,
        insets = {left=2, right=2, top=2, bottom=2},
    })
    header:SetBackdropColor(0, 0, 0, 0)
    header:SetBackdropBorderColor(colorRGB[1]*0.40, colorRGB[2]*0.40, colorRGB[3]*0.40, 0.35)

    local gradTex = header:CreateTexture(nil, "BACKGROUND")
    gradTex:SetAllPoints(header)
    gradTex:SetTexture("Interface\\Buttons\\WHITE8x8")
    local function ApplyGradient(hovered)
        local mul  = hovered and 0.75 or 0.55
        local mul2 = hovered and 0.25 or 0.15
        gradTex:SetGradient("HORIZONTAL",
            CreateColor(colorRGB[1]*mul,  colorRGB[2]*mul,  colorRGB[3]*mul,  hovered and 0.97 or 0.92),
            CreateColor(colorRGB[1]*mul2, colorRGB[2]*mul2, colorRGB[3]*mul2, hovered and 0.70 or 0.60))
    end
    ApplyGradient(false)
    header:SetScript("OnEnter", function() ApplyGradient(true) end)
    header:SetScript("OnLeave", function() ApplyGradient(false) end)

    local iconTex = header:CreateTexture(nil, "OVERLAY")
    iconTex:SetSize(18, 18)
    iconTex:SetPoint("LEFT", header, "LEFT", 8, 0)
    if iconPath then
        iconTex:SetTexture(iconPath)
        iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        iconTex:SetVertexColor(1, 1, 1, 0.85)
    else
        iconTex:SetAlpha(0)
    end

    local titleText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("LEFT", iconTex, "RIGHT", 7, 0)
    RegisterTrackedFont(titleText, 13, "OUTLINE")
    titleText:SetText(title)
    titleText:SetTextColor(1, 1, 1, 1)

    local arrowText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    arrowText:SetPoint("LEFT", titleText, "RIGHT", 8, 0)
    RegisterTrackedFont(arrowText, 11, "OUTLINE")
    arrowText:SetText(expanded and CreateAtlasMarkup("auctionhouse-ui-sortarrow", 10, 10) or CreateAtlasMarkup("common-icon-forwardarrow", 8, 13))
    arrowText:SetTextColor(1, 1, 1, 0.65)

    local content = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    content:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = false, tileSize = 16, edgeSize = 8,
        insets = {left=2, right=2, top=2, bottom=2},
    })
    content:SetBackdropColor(0.11, 0.09, 0.13, 0.72)
    content:SetBackdropBorderColor(colorRGB[1]*0.45, colorRGB[2]*0.45, colorRGB[3]*0.45, 0.55)

    local stripe = content:CreateTexture(nil, "BORDER")
    stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
    stripe:SetVertexColor(colorRGB[1], colorRGB[2], colorRGB[3], 0.85)
    stripe:SetPoint("TOPLEFT",    content, "TOPLEFT",    3, -3)
    stripe:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 3,  3)
    stripe:SetWidth(3)

    local sectionData = {
        key           = key,
        header        = header,
        content       = content,
        titleText     = titleText,
        arrowText     = arrowText,
        colorRGB      = colorRGB,
        expanded      = expanded,
        contentHeight = 100, -- caller overrides once its controls are built
    }

    header:SetScript("OnClick", function()
        sectionData.expanded = not sectionData.expanded
        sectionsTable[key] = sectionData.expanded
        arrowText:SetText(sectionData.expanded and CreateAtlasMarkup("auctionhouse-ui-sortarrow", 10, 10) or CreateAtlasMarkup("common-icon-forwardarrow", 8, 13))
        if onToggle then onToggle() end
    end)

    return sectionData
end

-- Stacks a list of sectionData tables (from PVPHUB_CreateCollapsibleCard)
-- vertically inside parent, starting at startY (default -8). Returns the
-- final yPos (negative), so the caller can size its scroll child or place a
-- footer below the last card.
function PVPHUB_RecalcCardPositions(parent, allSections, startY)
    local yPos = startY or -8
    for _, sec in ipairs(allSections) do
        sec.header:ClearAllPoints()
        sec.header:SetPoint("TOPLEFT",  parent, "TOPLEFT",  8, yPos)
        sec.header:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, yPos)
        yPos = yPos - 28

        sec.content:ClearAllPoints()
        sec.content:SetPoint("TOPLEFT",  parent, "TOPLEFT",  8, yPos)
        sec.content:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, yPos)

        if sec.expanded then
            sec.content:SetHeight(sec.contentHeight)
            sec.content:Show()
            yPos = yPos - sec.contentHeight
        else
            sec.content:SetHeight(0.01)
            sec.content:Hide()
        end
        yPos = yPos - 5 -- gap between sections
    end
    return yPos
end

-- Function to apply modern TWW checkbox styling with theme integration
local function ApplyModernCheckboxStyling(checkbox, themeColors)
    if not checkbox then return end
    
    local colors = themeColors or UI_CONSTANTS.COLORS
    
    -- Remove old template styling
    checkbox:SetNormalTexture("")
    checkbox:SetHighlightTexture("")
    checkbox:SetPushedTexture("")
    checkbox:SetCheckedTexture("")
    checkbox:SetDisabledTexture("")
    
    -- Remove background and border for cleaner look
    -- No background or border textures created
    
    -- Create hover effect (only on checkbox area)
    local hover = checkbox:CreateTexture(nil, "HIGHLIGHT")
    hover:SetSize(18, 18)
    hover:SetPoint("LEFT", checkbox, "LEFT", 0, 0)
    hover:SetTexture("Interface\\Buttons\\WHITE8x8")
    hover:SetVertexColor(colors.HEADER_COLOR[1] * 0.5, colors.HEADER_COLOR[2] * 0.5, colors.HEADER_COLOR[3] * 0.5, 0.3)
    hover:SetBlendMode("ADD")
    checkbox:SetHighlightTexture(hover)
    
    -- Create strong, visible checkmark using a modern gold/yellow color
    local checkmark = checkbox:CreateTexture(nil, "ARTWORK")
    checkmark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    checkmark:SetPoint("LEFT", checkbox, "LEFT", 1, 0)
    checkmark:SetSize(16, 16)
    -- Use a bright gold/yellow color for better visibility
    checkmark:SetVertexColor(1, 0.85, 0, 1) -- Bright gold color
    checkbox:SetCheckedTexture(checkmark)
    
    -- Adjust text positioning to prevent overlap with icons
    if checkbox.Text then
        checkbox.Text:ClearAllPoints()
        checkbox.Text:SetPoint("LEFT", checkbox, "LEFT", 25, 0)
    end
    
    -- Store styling info for theme updates (simplified since no bg/border)
    checkbox.modernStyling = {
        hoverColor = {colors.HEADER_COLOR[1] * 0.5, colors.HEADER_COLOR[2] * 0.5, colors.HEADER_COLOR[3] * 0.5, 0.3},
        checkColor = {1, 0.85, 0, 1} -- Bright gold color
    }
end

-- Function to update all modern-styled buttons and checkboxes when theme changes
local function UpdateModernButtonAndCheckboxStyling()
    -- Update all modern-styled buttons and checkboxes with new theme colors
    local colors = UI_CONSTANTS.COLORS
    
    -- Main window buttons use stock Blizzard style

    -- Compact settings window
    if PVPHUB.compactSettingsWindow then
        -- Apply button now uses classic styling, so no modern styling updates needed
        if PVPHUB.compactSettingsWindow.charCheckboxes then
            for _, cb in ipairs(PVPHUB.compactSettingsWindow.charCheckboxes) do
                if cb.modernStyling then ApplyModernCheckboxStyling(cb, colors) end
            end
        end
        if PVPHUB.compactSettingsWindow.ratingCheckboxes then
            for _, cb in ipairs(PVPHUB.compactSettingsWindow.ratingCheckboxes) do
                if cb.modernStyling then ApplyModernCheckboxStyling(cb, colors) end
            end
        end
        if PVPHUB.compactSettingsWindow.hideBGCheckbox and PVPHUB.compactSettingsWindow.hideBGCheckbox.modernStyling then
            ApplyModernCheckboxStyling(PVPHUB.compactSettingsWindow.hideBGCheckbox, colors)
        end
        if PVPHUB.compactSettingsWindow.hideInPvPCheckbox and PVPHUB.compactSettingsWindow.hideInPvPCheckbox.modernStyling then
            ApplyModernCheckboxStyling(PVPHUB.compactSettingsWindow.hideInPvPCheckbox, colors)
        end
        if PVPHUB.compactSettingsWindow.hideServerNamesCheckbox and PVPHUB.compactSettingsWindow.hideServerNamesCheckbox.modernStyling then
            ApplyModernCheckboxStyling(PVPHUB.compactSettingsWindow.hideServerNamesCheckbox, colors)
        end
    end
    
    -- Welcome window
    if PVPHUB.welcomeWindow then
        -- Blizzard buttons don't need custom styling, they automatically adapt to themes
        if PVPHUB.welcomeWindow.dontShowCheckbox and PVPHUB.welcomeWindow.dontShowCheckbox.modernStyling then
            ApplyModernCheckboxStyling(PVPHUB.welcomeWindow.dontShowCheckbox, colors)
        end
    end

    -- Refresh all dropdown button colors to match the new theme
    local dropdownsToRefresh = {
        _G["PVPHUBSortDropdown"],
        _G["PVPHUBColumnDropdown"],
        _G["PVPHUBThemeDropdown"],
    }
    if PVPHUB.window then
        if PVPHUB.window.fontDropdown        then table.insert(dropdownsToRefresh, PVPHUB.window.fontDropdown)        end
        if PVPHUB.window.themeDropdown       then table.insert(dropdownsToRefresh, PVPHUB.window.themeDropdown)       end
        if PVPHUB.window.dateFormatDropdown  then table.insert(dropdownsToRefresh, PVPHUB.window.dateFormatDropdown)  end
    end
    for _, dd in ipairs(dropdownsToRefresh) do
        RefreshDropdownColors(dd)
    end

    -- Refresh close button (silver — fixed, not theme-dependent)
    if PVPHUB.window and PVPHUB.window.closeButton then
        local cb = PVPHUB.window.closeButton
        if cb.normalTex    then cb.normalTex:SetVertexColor(0.82, 0.82, 0.88, 1) end
        if cb.pushedTex    then cb.pushedTex:SetVertexColor(0.55, 0.55, 0.60, 1) end
        if cb.highlightTex then cb.highlightTex:SetVertexColor(1, 1, 1, 1) end
    end

end

local function RefreshAllWindows()
    -- Refresh main window if it exists
    if PVPHUB.window then
        -- Update main window colors
        local opacity = PVPHUB_SETTINGS.windowOpacity or 0.95
        if PVPHUB.window.bgTex then
            local c = UI_CONSTANTS.COLORS.WINDOW_BG
            ApplyWindowBGColor(PVPHUB.window, c[4] * opacity)
        end
        if PVPHUB.window.borderTex then
            local b = UI_CONSTANTS.COLORS.WINDOW_BORDER
            PVPHUB.window.borderTex:SetVertexColor(b[1], b[2], b[3], (b[4] or 1) * 0.3)
        end
        if PVPHUB.window.glowLayers then
            local g = UI_CONSTANTS.COLORS.WINDOW_GLOW
            local alphas = {0.25, 0.14, 0.07, 0.03}
            for i, tex in ipairs(PVPHUB.window.glowLayers) do
                tex:SetVertexColor(g[1], g[2], g[3], (alphas[i] or 0.05) * opacity)
            end
        end
        
        -- Update title color
        if PVPHUB.window.title then
            PVPHUB.window.title:SetTextColor(unpack(UI_CONSTANTS.COLORS.TITLE_COLOR))
        end
        
        -- Update scale slider with theme colors
        if PVPHUB.window.scaleSlider then
            -- The slider itself is repainted by PVPHUB.UI.RefreshTheme; just update label color
            if PVPHUB.window.scaleLabel then
                PVPHUB.window.scaleLabel:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))
            end
        end
        
        -- Update summary text color
        if PVPHUB.window.summaryText then
            PVPHUB.window.summaryText:SetTextColor(1, 1, 1, 1)
        end
        
        -- Update theme dropdown text
        if PVPHUB.window.themeDropdown then
            local themeNames = { BLUE = "Blue", RED = "Red", DARK = "Dark", MIDNIGHT = "Midnight", AURORA = "Aurora", GRAPHITE = "Graphite", CLASS = "Class" }
            local currentTheme = PVPHUB_SETTINGS.colorTheme or "RED"
            UIDropDownMenu_SetText(PVPHUB.window.themeDropdown, themeNames[currentTheme] or "Theme")
        end
        
        -- Update decorative lines
        if PVPHUB.window.titleLine then
            PVPHUB.window.titleLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.ACCENT_LINE))
        end
        
        if PVPHUB.window.summaryTopLine then
            PVPHUB.window.summaryTopLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.SUMMARY_LINE))
        end
        
        -- Refresh content to update headers and row backgrounds - BUT ONLY if in characters tab
        if PVPHUB.window.UpdateContent and PVPHUB.window.currentTab == "characters" then
            PVPHUB.window:UpdateContent()
        end
        
        -- Apply modern scrollbar styling to main window
        if PVPHUB.window.scrollFrame then
            ApplyModernScrollbarStyling(PVPHUB.window.scrollFrame, UI_CONSTANTS.COLORS)
        end
        
        -- Apply modern scrollbar styling to settings tab
        if PVPHUB.window.settingsScrollFrame then
            ApplyModernScrollbarStyling(PVPHUB.window.settingsScrollFrame, UI_CONSTANTS.COLORS)
        end
    end
    
    -- Refresh compact window if it exists
    if PVPHUB.compactWindow then
        if PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.hideBackground then
            PVPHUB.compactWindow:SetBackdropColor(0, 0, 0, 0)
        else
            local color = PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.backgroundColor or {unpack(UI_CONSTANTS.COLORS.COMPACT_BG)}
            PVPHUB.compactWindow:SetBackdropColor(color[1], color[2], color[3], color[4] or 0.8)
        end
        -- Update compact scale slider
        if PVPHUB.compactWindow.scaleSlider then
            PVPHUB.compactWindow.scaleLabel:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))
        end
        -- Refresh compact window content
        if PVPHUB.UpdateCompactWindow then
            PVPHUB:UpdateCompactWindow()
        end
    end
    
    -- Refresh settings window if it exists
    -- (It has no backdrop to color: it draws its own background, and a
    -- theme change rebuilds it, see RefreshCompactTheme in compact.lua.)
    if PVPHUB.compactSettingsWindow then
        
        -- Update settings window title
        if PVPHUB.compactSettingsWindow.title then
            PVPHUB.compactSettingsWindow.title:SetTextColor(unpack(UI_CONSTANTS.COLORS.TITLE_COLOR))
        end
        
        -- Apply modern scrollbar styling to settings window
        if PVPHUB.compactSettingsWindow.charScrollFrame then
            ApplyModernScrollbarStyling(PVPHUB.compactSettingsWindow.charScrollFrame, UI_CONSTANTS.COLORS)
        end
    end
    
    -- Update all modern-styled buttons and checkboxes
    UpdateModernButtonAndCheckboxStyling()
end

-- Initialize theme immediately after function definition
ApplyTheme()

-- Enhanced function with custom max length parameter
local function CreateSafeCharacterDisplayWithLength(charKey, isCompactMode, maxDisplayLength)
    if not charKey or charKey == "" then
        return "Unknown Character"
    end
    
    -- Split character name and realm
    local name, realm = strsplit("-", charKey, 2)
    if not name or name == "" then
        return charKey -- Fallback to original if split fails
    end
    
    -- Hide server names based on the appropriate setting for each window type
    local shouldHideServerNames = false
    if isCompactMode then
        -- Compact window uses its own setting
        shouldHideServerNames = PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.hideServerNames
    else
        -- Main window uses main window setting
        shouldHideServerNames = PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.hideServerNames
    end
    
    -- If hiding server names, just return the character name
    if shouldHideServerNames then
        return name
    end
    
    -- If showing server names, truncate the SERVER name if the total length exceeds maxDisplayLength
    if realm and maxDisplayLength and maxDisplayLength > 0 then
        local fullName = string.format("%s-%s", name, realm)
        if string.len(fullName) > maxDisplayLength then
            -- Calculate how much space we have for the realm after keeping the full character name
            local remainingSpace = maxDisplayLength - string.len(name) - 1 -- -1 for the dash
            if remainingSpace > 3 then -- Need at least 3 chars for "xx."
                -- Truncate the realm/server name, not the character name
                if string.utf8len then
                    if string.utf8len(realm) > remainingSpace - 2 then
                        realm = string.utf8sub(realm, 1, remainingSpace - 3) .. "..."
                    end
                else
                    -- Fallback: regular truncation
                    realm = string.sub(realm, 1, remainingSpace - 3) .. "..."
                end
            else
                -- If no space for server name, hide it completely
                return name
            end
        end
    end
    
    -- Return character name with (possibly truncated) server name
    return realm and string.format("%s-%s", name, realm) or name
end

-- Create custom character tooltip frame
local CharacterTooltip = nil

local function CreateCharacterTooltip()
    if CharacterTooltip then
        return CharacterTooltip
    end
    
    CharacterTooltip = CreateFrame("GameTooltip", "PVPHUBCharacterTooltip", UIParent, "GameTooltipTemplate")
    CharacterTooltip:SetFrameStrata("TOOLTIP")
    CharacterTooltip:SetClampedToScreen(true)
    return CharacterTooltip
end

-- Helper function to format numbers with thousand separators (e.g., 6110 -> 6.110)
-- Thousand-separated number string, e.g. 12345 -> "12.345" (period, not comma
-- — matches the EU-style separator used throughout PVPHUB's UI).
local function FormatNumber(num)
    if not num or num == 0 then return "0" end

    local str = tostring(num)
    local result = ""
    local len = string.len(str)

    for i = 1, len do
        local char = string.sub(str, i, i)
        result = result .. char

        -- Add period every 3 digits from the right
        local remaining = len - i
        if remaining > 0 and remaining % 3 == 0 then
            result = result .. "."
        end
    end

    return result
end

-- Function to show character tooltip with detailed information
local function ShowCharacterTooltip(charKey, anchor)
    if not charKey or charKey == "" then
        return
    end
    
    local data = PVPHUB_DB[charKey]
    if not data then
        return
    end
    
    -- Split character name and realm
    local name, realm = strsplit("-", charKey, 2)
    if not name then
        name = charKey
    end
    
    -- Create and use custom tooltip
    local tooltip = CreateCharacterTooltip()
    
    tooltip:SetOwner(anchor, "ANCHOR_CURSOR")
    tooltip:ClearLines()
    
    -- Character name as title with class color
    tooltip:SetText("|cffFFD700Character|r", 1, 1, 1, 1, true)
    
    -- Get class color for character name
    local classColor = "|cffffffff" -- Default white
    if data.class then
        local classColors = {
            DEATHKNIGHT = "|cffc41e3a",
            DEMONHUNTER = "|cffa330c9",
            DRUID = "|cffff7c0a",
            EVOKER = "|cff33937f",
            HUNTER = "|cffaad372",
            MAGE = "|cff3fc7eb",
            MONK = "|cff00ff98",
            PALADIN = "|cfff48cba",
            PRIEST = "|cffffffff",
            ROGUE = "|cfffff468",
            SHAMAN = "|cff0070dd",
            WARLOCK = "|cff8788ee",
            WARRIOR = "|cffc69b6d"
        }
        classColor = classColors[data.class:upper()] or "|cffffffff"
    end
    
    tooltip:AddLine(classColor .. name .. "|r", 1, 1, 1)
    
    -- Realm
    if realm then
        tooltip:AddLine(" ")
        tooltip:AddLine("|cffFFD700Realm:|r", 1, 1, 1)
        tooltip:AddLine(realm, 0.8, 0.8, 1)
    end
    
    -- PVP Item Level only
    tooltip:AddLine(" ")
    local pvpItemLevel = data.pvpItemLevel or 0
    
    if pvpItemLevel > 0 then
        tooltip:AddLine("|cffFFD700PvP Item Level:|r", 1, 1, 1)
        tooltip:AddLine(tostring(pvpItemLevel), 0.8, 1, 0.8)
    else
        tooltip:AddLine("|cffFFD700PvP Item Level:|r", 1, 1, 1)
        tooltip:AddLine("Not available", 0.6, 0.6, 0.6)
    end
    
    -- Gold
    tooltip:AddLine(" ")
    tooltip:AddLine("|cffFFD700Gold:|r", 1, 1, 1)
    local gold = data.gold or 0
    if gold > 0 then
        -- Convert copper to gold/silver/copper and format like Blizzard UI
        local goldAmount = math.floor(gold / 10000)
        local silverAmount = math.floor((gold % 10000) / 100)
        local copperAmount = gold % 100
        
        local goldText = ""
        if goldAmount > 0 then
            goldText = FormatNumber(goldAmount) .. "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t"
            if silverAmount > 0 then
                goldText = goldText .. " " .. FormatNumber(silverAmount) .. "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
            end
            if copperAmount > 0 then
                goldText = goldText .. " " .. FormatNumber(copperAmount) .. "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
            end
        elseif silverAmount > 0 then
            goldText = FormatNumber(silverAmount) .. "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t"
            if copperAmount > 0 then
                goldText = goldText .. " " .. FormatNumber(copperAmount) .. "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
            end
        else
            goldText = FormatNumber(copperAmount) .. "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t"
        end
        
        tooltip:AddLine(goldText, 1, 1, 1)
    else
        tooltip:AddLine("0|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t", 0.6, 0.6, 0.6)
    end
    
    -- Last Updated
    tooltip:AddLine(" ")
    tooltip:AddLine("|cffFFD700Last Updated:|r", 1, 1, 1)
    if data.lastSeen then
        local currentTime = GetServerTime()
        local timeDiff = currentTime - data.lastSeen
        local daysDiff = math.floor(timeDiff / (24 * 60 * 60))
        
        local lastSeenText = ""
        local r, g, b = 1, 1, 1 -- Default white
        
        if daysDiff == 0 then
            lastSeenText = "Today"
            r, g, b = 0.2, 1, 0.2 -- Green for recent
        elseif daysDiff == 1 then
            lastSeenText = "Yesterday"
            r, g, b = 0.8, 1, 0.2 -- Yellow-green
        elseif daysDiff < 7 then
            lastSeenText = daysDiff .. " days ago"
            r, g, b = 1, 0.8, 0.2 -- Orange for getting old
        elseif daysDiff < 30 then
            lastSeenText = daysDiff .. " days ago"
            r, g, b = 1, 0.4, 0.2 -- Red-orange for old
        else
            lastSeenText = daysDiff .. " days ago"
            r, g, b = 1, 0.2, 0.2 -- Red for very old
        end
        
        tooltip:AddLine(lastSeenText, r, g, b)
    else
        tooltip:AddLine("Unknown", 0.6, 0.6, 0.6)
    end

    tooltip:Show()
end

-- Function to hide character tooltip
local function HideCharacterTooltip()
    if CharacterTooltip then
        CharacterTooltip:Hide()
    end
end

local function GetRatingColor(rating)
    -- "Plain Rating Colors" setting: every rating in white, no tier colors
    if PVPHUB_SETTINGS and PVPHUB_SETTINGS.plainRatingColors then
        return "|cffffffff"
    end
    -- Everything below 1800: white
    if rating < 1800 then
        return "|cffffffff"
    elseif rating < 1950 then
        -- 1800+: green
        return "|cff00ff00"
    elseif rating < 2100 then
        -- 1950+: blue
        return "|cff0070dd"
    elseif rating < 2300 then
        -- 2100+: purple
        return "|cffa335ee"
    elseif rating < 2700 then
        -- 2300+: orange (elite)
        return "|cffff8000"
    else
        -- 2700+: orange (glow effect not natively possible in WoW fontstrings, but you can add a star or special icon)
        -- Optionally, you could add a star icon or similar to indicate glow
        return "|cffff8000" -- |TInterface\\Common\\FavoritesIcon:14|t can be appended for a 'glow' effect
    end
end

-- Function to format numbers with periods as thousand separators (e.g., 15000 -> 15.000)
-- Is this character's stored season-scoped data from the CURRENT season?
--
-- This is what replaced deleting the data outright on a season boundary. The
-- old design cleared every character's ratings/history the moment a season
-- change was detected, which meant one false positive destroyed the whole
-- roster's data irreversibly — and that is exactly what happened when a weekly
-- Conquest cap bump was mistaken for a new season (CHANGELOG v6.6.3).
--
-- Keeping the data and filtering it at display time makes a misdetection
-- cosmetic instead of destructive: the numbers show as "last season" until the
-- character logs in and reports fresh data, which re-stamps the tag.
--
-- seasonTag is written by pvp_tracking's SaveBracketStats alongside the flat
-- rating fields. Data saved before this existed carries no tag at all — that
-- is treated as current rather than stale, so upgrading doesn't make everyone's
-- ratings vanish behind a "(last season)" label on first login.
local function IsSeasonDataCurrent(data)
    if type(data) ~= "table" then return false end
    local tag = data.seasonTag
    if not tag then return true end          -- pre-tag data: benefit of the doubt
    local current = PVPHUB_SETTINGS and PVPHUB_SETTINGS.lastKnownSeasonID
    if not current or current <= 0 then return true end
    return tag == current
end

local function GetCurrencyColor(amount, currencyType, data)
    local currencyID = CURRENCY_IDS[currencyType]
    local cap = nil
    
    -- Handle currencies with automatic cap detection (Honor, Conquest, Bloody Tokens)
    if currencyID then
        local _cap = GetCachedCurrencyCap(currencyID)
        if _cap > 0 then cap = _cap end
    elseif currencyType == "bloodstones" then
        -- Check if heliotrope have a detectable cap via item information
        -- For now, keep the 1000 cap but this could be made dynamic in the future
        cap = 1000
    end
    
    -- Special handling for conquest and bloody tokens - use season maximum for color
    if (currencyType == "conquest" or currencyType == "bloodytokens") and data then
        local weeklyDataKey = currencyType .. "WeeklyData"
        local seasonData = data[weeklyDataKey]
        
        -- Only colour by season progress when that progress is actually from
        -- the current season. Clearing conquestWeeklyData used to be part of
        -- the season wipe precisely so a stale seasonMaximum wouldn't paint
        -- every alt red ("fully capped") on day one of a new season. Nothing
        -- is deleted any more, so the staleness is filtered here instead.
        if seasonData and seasonData.seasonMaximum and cap and cap > 0
           and IsSeasonDataCurrent(data) then
            -- Color based on season maximum progress, not weekly progress
            local seasonPercentage = seasonData.seasonMaximum / cap
            
            -- If season maximum exceeds cap, show red (fully earned)
            if seasonPercentage >= 1.0 then
                return "|cffff0000" -- Red for season cap reached
            end
            
            -- Use season progress for color calculation
            for _, tier in ipairs(CURRENCY_TIER_COLORS) do
                if seasonPercentage >= tier.threshold then
                    return tier.color
                end
            end
        end
    end
    
    -- No cap detected or cap is 0 - use default white color
    if not cap or cap == 0 then
        return "|cffffffff"
    end
    
    -- Apply color based on percentage of cap reached (same system as Honor)
    local percentage = amount / cap
    for _, tier in ipairs(CURRENCY_TIER_COLORS) do
        if percentage >= tier.threshold then
            return tier.color
        end
    end
    return "|cffffffff"
end

-- Returns (currentRating, displaySpecID, specCount, highestRating) for any bracket.
-- bracketKey defaults to "ratingShuffle" for backwards compatibility.
-- Handles both flat numbers (2v2, 3v3, legacy) and per-spec tables (Shuffle, Blitz).
local function GetShuffleDisplayInfo(data, charKey, bracketKey)
    bracketKey = bracketKey or "ratingShuffle"
    local bracketData = data[bracketKey]

    -- 5th return is "is this from the current season" — callers that dim or
    -- exclude last-season values read it; older callers ignoring it are
    -- unaffected, since extra Lua return values are simply dropped.
    local isCurrent = IsSeasonDataCurrent(data)

    -- Flat number: 2v2/3v3, or legacy format before per-spec storage
    if type(bracketData) == "number" then
        return bracketData, nil, 1, bracketData, isCurrent
    end

    -- Per-spec table: Shuffle and Blitz
    if type(bracketData) == "table" then
        local currentSpecRating = 0
        local highestRating = 0
        local specCount = 0
        local currentSpecID = data.specID or data.lastActiveSpecID
        local highestSpecID = nil
        local displaySpecID = currentSpecID

        for specID, rating in pairs(bracketData) do
            if rating > 0 then
                specCount = specCount + 1
                if rating > highestRating then
                    highestRating = rating
                    highestSpecID = specID
                end
                if specID == currentSpecID then
                    currentSpecRating = rating
                end
            end
        end

        -- Only fall back to the highest spec when the current spec is genuinely
        -- unknown. A known spec with 0 rating means no history yet — keep 0.
        if (not currentSpecID or currentSpecID == 0) and highestRating > 0 then
            currentSpecRating = highestRating
            displaySpecID = highestSpecID
        end

        return currentSpecRating, displaySpecID, specCount, highestRating, isCurrent
    end

    return 0, nil, 0, 0, isCurrent
end

-- Helpers the card view (modules/cards.lua) shares with the list. Exposed as
-- fields because this file is at Lua's 200-local limit and the module loads
-- after it.
PVPHUB._GetRatingColor             = GetRatingColor
PVPHUB._GetCurrencyColor           = GetCurrencyColor
PVPHUB._GetShuffleDisplayInfo      = GetShuffleDisplayInfo
PVPHUB._GetCachedSpecInfo          = GetCachedSpecInfo
PVPHUB._FormatNumber               = FormatNumber
PVPHUB._IsCharacterStaleThisSeason = IsCharacterStaleThisSeason
PVPHUB._ShowCharacterTooltip       = ShowCharacterTooltip
PVPHUB._HideCharacterTooltip       = HideCharacterTooltip
PVPHUB._GetFullName                = GetFullName
PVPHUB._CLASS_ICON_PATHS           = CLASS_ICON_PATHS
PVPHUB._GetCharacterGroup          = GetCharacterGroup
PVPHUB._MoveCharacterToGroup       = MoveCharacterToGroup
PVPHUB._ReorderGroup               = ReorderGroup
PVPHUB._FormatTimestamp            = FormatTimestamp

local function CreateCharacterName(entry, isCompactMode, suppressSpecIcon, suppressCurrentIndicator)
    local data = entry.data
    local class = data.class or "PRIEST"
    local color = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
    
    -- Spec icon (suppressed when rendered as a separate texture element in main list)
    local specIcon = ""
    if not suppressSpecIcon and data.specID then
        local _si = GetCachedSpecInfo(data.specID)
        if _si and _si.icon then
            specIcon = "|T" .. _si.icon .. ":14|t "
        end
    end
    
    -- Check for indicators that will add width
    local hasCurrentIndicator = not suppressCurrentIndicator and entry.char == GetFullName()
    local pinnedChar = PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.pinnedCharacter
    local hasPinIndicator = pinnedChar == entry.char
    
    -- Calculate reduced max length based on icons present
    local iconCount = 0
    if specIcon ~= "" then iconCount = iconCount + 1 end
    if hasCurrentIndicator then iconCount = iconCount + 1 end
    if hasPinIndicator then iconCount = iconCount + 1 end
    
    -- Be more generous with space calculation - icons don't take as much space as we thought
    local baseMaxLength = isCompactMode and 12 or 30  -- Increased to 30 to match wider column
    local adjustedMaxLength = math.max(20, baseMaxLength - (iconCount * 1)) -- Higher minimum of 20 chars
    
    -- Use safe character display for better Unicode handling with adjusted length
    local displayName = CreateSafeCharacterDisplayWithLength(entry.char, isCompactMode, adjustedMaxLength)

    -- Build the icon prefix in a fixed order (spec/class icon, then current-character
    -- dot, then pin icon) so placement stays consistent whether specIcon is rendered
    -- here or suppressed and prepended externally (e.g. compact.lua's pinned-spec rows).
    local prefix = specIcon
    if hasCurrentIndicator then
        prefix = prefix .. "|TInterface\\Common\\Indicator-Green:12|t "
    end
    if hasPinIndicator then
        prefix = prefix .. "|TInterface\\Minimap\\UI-Minimap-ZoomInButton-Up:14|t "
    end

    local coloredName = string.format("%s|c%s%s|r", prefix, color.colorStr or "ffffffff", displayName)

    return coloredName
end

-- Data Update Functions with Protection
local function UpdateCurrencyData()
    local charKey = GetFullName()
    if not charKey or charKey == "" or charKey == "-" then 
        DebugPrint("Invalid character name, skipping data update")
        return 
    end
    
    if PVPHUB_IGNORED[charKey] then return end
    
    -- Ensure database integrity
    if not ValidateAndRestoreData() then
        DebugPrint("Database validation failed during currency update")
    end
    
    -- Create backup before making changes
    CreateDataBackup()

    -- Auto-detect PvP season changes and reset stale seasonal tracking data.
    -- This handles the case where conquest was uncapped (pre-season) and a new
    -- capped season starts - without this the old seasonMaximum would make every
    -- character look "fully capped" on day 1 of the new season.
    --
    -- currentSeason (C_PvP.GetUIDisplaySeason()) is the ONLY signal trusted
    -- here. An earlier version also treated a Conquest cap change as a
    -- season-boundary signal, as a fallback for the season-ID flag lagging
    -- the real rollover by a day or so - but the cap also legitimately
    -- ramps up mid-season during a season's first several weeks, and that
    -- ramp lands on an ordinary weekly ID reset, not a season change. That
    -- fallback caused a real incident (see CHANGELOG v6.6.3): a weekly
    -- reset got mistaken for a new season and wiped every character's
    -- ratings/history. A weekly ID reset is never a season change, so cap
    -- changes are no longer used to trigger this wipe at all - the
    -- per-currency sanity clamp further below (search "Sanity clamp")
    -- already independently prevents the "impossible tooltip number" case
    -- the cap fallback was originally added for, without needing a wipe.
    local currentSeason = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
    local lastSeason       = PVPHUB_SETTINGS.lastKnownSeasonID or 0
    local seasonChangedByID = currentSeason > 0 and currentSeason ~= lastSeason

    if seasonChangedByID then
        DebugPrint(string.format("Season change detected (season %d -> %d)", lastSeason, currentSeason))

        -- NOTHING IS DELETED HERE. This block used to call
        -- ClearCharacterSeasonData for every stored character, which made a
        -- single false-positive season detection destroy the entire roster's
        -- ratings, win/loss records and match history irreversibly — and that
        -- is precisely what happened when a weekly Conquest cap increase was
        -- read as a season change (CHANGELOG v6.6.3): 45 of 54 characters lost
        -- everything, unrecoverably, because the rotating backup had already
        -- cycled past the pre-wipe state.
        --
        -- The stated reason for deleting was a DISPLAY concern: an alt that
        -- hasn't logged in yet would otherwise keep showing last season's
        -- numbers as if they were current. That doesn't require deletion —
        -- IsSeasonDataCurrent() now filters those values at display time
        -- instead, and the data stays put. A misdetection is therefore
        -- cosmetic and self-healing (logging the character in re-stamps it)
        -- rather than destructive.
        --
        -- Explicit, user-initiated wipes ("Start Fresh", "Reset All Data")
        -- still delete, because there deletion is the intent.
        SnapshotWipeBackup("automatic season change")
        -- 7.0: file every character's last season in the season archive
        -- (copies only, see modules/seasons.lua)
        if PVPHUB.Seasons then PVPHUB.Seasons.ArchiveAll() end

        PVPHUB_SETTINGS.lastKnownSeasonID = currentSeason
        -- Anchor point for IsCharacterStaleThisSeason: any character whose
        -- lastSeen predates this moment hasn't reported in since the season
        -- changed and gets dimmed in the roster until it logs in again.
        PVPHUB_SETTINGS.seasonStartTimestamp = GetServerTime()
        PVPHubPrint("|cff33ff66[PVPHUB]|r New PvP season detected. Last season's numbers are kept and shown as \"(last season)\" until each character logs in.")
    end

    -- Bootstrap: if a season boundary was already detected and reset under an
    -- older addon version (before seasonStartTimestamp existed), anchor it
    -- now rather than leaving every character permanently un-flaggable.
    if not PVPHUB_SETTINGS.seasonStartTimestamp then
        PVPHUB_SETTINGS.seasonStartTimestamp = GetServerTime()
    end

    PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}

    -- Update currencies with error protection
    for currencyType, id in pairs(CURRENCY_IDS) do
        local success, info = pcall(C_CurrencyInfo.GetCurrencyInfo, id)
        if success and info then
            local currentAmount = info.quantity or 0
            local previousAmount = PVPHUB_DB[charKey][currencyType] or 0
            
            -- Special handling for conquest and bloody tokens to track season maximum
            if currencyType == "conquest" or currencyType == "bloodytokens" then
                -- Initialize season tracking if it doesn't exist
                local seasonDataKey = currencyType .. "WeeklyData" -- Keep same key for compatibility
                PVPHUB_DB[charKey][seasonDataKey] = PVPHUB_DB[charKey][seasonDataKey] or {}
                local seasonData = PVPHUB_DB[charKey][seasonDataKey]
                
                -- Initialize season maximum tracking
                if not seasonData.seasonMaximum then
                    -- Debug: Print all available currency info fields
                    DebugPrint("=== " .. currencyType .. " Currency Info Debug ===")
                    DebugPrint("  Current Amount: " .. currentAmount)
                    for k, v in pairs(info) do
                        DebugPrint("  " .. tostring(k) .. ": " .. tostring(v))
                    end
                    DebugPrint("==========================================")
                    
                    -- Calculate season maximum using available Blizzard data
                    local totalEarned = info.totalEarned or 0
                    local weeklyEarned = info.quantityEarnedThisWeek or 0
                    
                    -- The season maximum should be the highest amount ever held
                    -- This is typically: current amount + what was already spent this season
                    local estimatedMaximum = currentAmount
                    
                    -- If we have totalEarned, that represents total earned this season
                    if totalEarned > 0 then
                        estimatedMaximum = math.max(estimatedMaximum, totalEarned)
                        DebugPrint("Using totalEarned (" .. totalEarned .. ") as season maximum base")
                    end
                    
                    -- For conquest/bloody tokens, totalEarned should give us the real season maximum
                    if currencyType == "conquest" or currencyType == "bloodytokens" then
                        if totalEarned > currentAmount then
                            -- This means some was spent, totalEarned is the real maximum reached
                            estimatedMaximum = totalEarned
                            DebugPrint("Detected spending: current=" .. currentAmount .. ", totalEarned=" .. totalEarned .. ", using totalEarned as maximum")
                        else
                            -- No spending yet, current amount is the maximum
                            estimatedMaximum = currentAmount
                            DebugPrint("No spending detected, using current amount as maximum: " .. currentAmount)
                        end
                    end
                    
                    seasonData.seasonMaximum = estimatedMaximum
                    DebugPrint("Setting " .. currencyType .. " season maximum to: " .. estimatedMaximum)
                else
                    -- Update existing season maximum if we have better data
                    local totalEarned = info.totalEarned or 0
                    if totalEarned > (seasonData.seasonMaximum or 0) then
                        seasonData.seasonMaximum = totalEarned
                        DebugPrint("Updated " .. currencyType .. " season maximum to totalEarned: " .. totalEarned)
                    end
                end
                
                -- Track the highest amount ever reached this season
                -- Use totalEarned as the authoritative source for season maximum
                local totalEarned = info.totalEarned or 0
                
                if totalEarned > (seasonData.seasonMaximum or 0) then
                    seasonData.seasonMaximum = totalEarned
                    DebugPrint("Updated " .. currencyType .. " season maximum to: " .. totalEarned .. " (from totalEarned)")
                end
                
                -- Also check current amount in case totalEarned isn't available
                if currentAmount > (seasonData.seasonMaximum or 0) then
                    seasonData.seasonMaximum = currentAmount
                    DebugPrint("Updated " .. currencyType .. " season maximum to: " .. currentAmount .. " (from current amount)")
                end
                
                -- Force recalculation command (can be triggered manually)
                if seasonData.forceRecalculate then
                    seasonData.forceRecalculate = nil  -- Clear the flag
                    local totalEarned = info.totalEarned or 0
                    seasonData.seasonMaximum = math.max(totalEarned, currentAmount)
                    DebugPrint("Force recalculated " .. currencyType .. " season maximum to: " .. seasonData.seasonMaximum)
                end

                -- Sanity clamp: a stored season maximum can never legitimately
                -- exceed the currency's live cap. If it does, it's leftover
                -- from a prior (higher-cap) season that the season-change
                -- check above didn't catch in time (e.g. Blizzard's own
                -- totalEarned/season counters lagging the cap/curve update) -
                -- reset it from the live current amount so the tooltip can't
                -- show an impossible "5679 / 1600".
                if info.maxQuantity and info.maxQuantity > 0 and (seasonData.seasonMaximum or 0) > info.maxQuantity then
                    DebugPrint(currencyType .. " season maximum (" .. seasonData.seasonMaximum .. ") exceeds live cap (" ..
                        info.maxQuantity .. ") - stale prior-season data, resetting to current amount")
                    seasonData.seasonMaximum = currentAmount
                end

                -- For weekly cap detection, we still need to track weekly earnings
                local currentWeek = math.floor(GetServerTime() / (7 * 24 * 60 * 60))
                local weeklyEarned = info.quantityEarnedThisWeek or 0
                
                -- Initialize weekly tracking for cap detection
                if not seasonData.week or seasonData.week ~= currentWeek then
                    -- New week - reset weekly tracking but keep season maximum
                    seasonData.week = currentWeek
                    seasonData.weeklyEarned = 0
                    seasonData.cappedThisWeek = false
                end
                
                -- Use Blizzard's weekly earned data for more accuracy
                seasonData.weeklyEarned = weeklyEarned
                -- Store the weekly cap so alts can display progress even when offline
                if info.maxQuantity and info.maxQuantity > 0 then
                    seasonData.weeklyCapAmount = info.maxQuantity
                end
                
                -- Debug: Show all the values we're working with. Guarded here
                -- rather than relying on DebugPrint's own check, since this
                -- runs on every data update and the strings would otherwise be
                -- built (and thrown away) each time.
                if PVPHUB_DEBUG then
                    DebugPrint("=== " .. currencyType .. " Weekly Tracking Debug ===")
                    DebugPrint("  Current Amount: " .. currentAmount)
                    DebugPrint("  Previous Amount: " .. previousAmount)
                    DebugPrint("  Weekly Earned (Blizzard): " .. weeklyEarned)
                    DebugPrint("  Total Earned (Blizzard): " .. (info.totalEarned or 0))
                    DebugPrint("  Season Maximum: " .. (seasonData.seasonMaximum or 0))
                    DebugPrint("  Weekly Cap: " .. (info.maxQuantity or 0))
                    DebugPrint("==============================================")
                end
                
                -- Check if weekly cap reached
                if info.maxQuantity and info.maxQuantity > 0 then
                    if weeklyEarned and weeklyEarned >= info.maxQuantity then
                        seasonData.cappedThisWeek = true
                        DebugPrint(currencyType .. " weekly cap reached: " .. weeklyEarned .. "/" .. info.maxQuantity)
                    else
                        seasonData.cappedThisWeek = false
                        DebugPrint(currencyType .. " weekly cap NOT reached: " .. (weeklyEarned or 0) .. "/" .. info.maxQuantity)
                    end
                end
                
                seasonData.lastUpdate = GetServerTime()
            end
            
            PVPHUB_DB[charKey][currencyType] = currentAmount
        else
            DebugPrint("Failed to get " .. currencyType .. " data")
        end
    end

    -- Update heliotrope with error protection
    local success, itemCount = pcall(GetItemCountSafe, BLOODSTONE_ITEM_ID)
    if success then
        PVPHUB_DB[charKey].bloodstones = itemCount or 0
    end

    -- Update character info with error protection
    local specIndex = GetSpecIndex()
    if specIndex then
        local success, specID = pcall(GetSpecInfo, specIndex)
        -- Guard against specID=0: in Lua 0 is truthy, so an explicit > 0 check is required
        if success and specID and specID > 0 then
            PVPHUB_DB[charKey].specID = specID
            PVPHUB_DB[charKey].lastActiveSpecID = specID
        end
    end

    local _, class = UnitClass("player")
    local race = select(2, UnitRace("player"))
    local gender = UnitSex("player")
    
    if class then PVPHUB_DB[charKey].class = class end
    if race then PVPHUB_DB[charKey].race = race end
    if gender then PVPHUB_DB[charKey].gender = gender end
    
    -- Store original character name for display purposes (helps with non-Latin characters)
    local originalName = UnitName("player")
    if originalName and originalName ~= "" then
        PVPHUB_DB[charKey].displayName = originalName
    end

    PVPHUB.RefreshUI()
end
-- Used by /pvphub resetseason to recalculate right away
PVPHUB.UpdateCurrencyData = UpdateCurrencyData

-- Helper function to store/retrieve last known MMR for each spec
local function UpdateSpecMMRStorage(charKey, pvphubKey, specID, mmrValue)
    if not charKey or not pvphubKey or not specID or not mmrValue then return end
    
    -- Initialize storage
    PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}
    PVPHUB_DB[charKey].lastKnownMMR = PVPHUB_DB[charKey].lastKnownMMR or {}
    PVPHUB_DB[charKey].lastKnownMMR[pvphubKey] = PVPHUB_DB[charKey].lastKnownMMR[pvphubKey] or {}
    
    -- Store the last known MMR for this spec
    PVPHUB_DB[charKey].lastKnownMMR[pvphubKey][specID] = {
        mmr = mmrValue,
        timestamp = GetServerTime(),
        specID = specID
    }
end

local function GetAllSpecMMRs(charKey, pvphubKey)
    if not charKey or not pvphubKey then return {} end
    if not PVPHUB_DB[charKey] or not PVPHUB_DB[charKey].lastKnownMMR then return {} end
    
    return PVPHUB_DB[charKey].lastKnownMMR[pvphubKey] or {}
end

-- MMR Tracking functionality
-- Safely extract a number from a potentially tainted API value.
-- WoW secret numbers are truthy so "val or 0" won't fall back to 0;
-- wrapping in pcall lets us detect and discard them safely.
local function SafeN(val)
    if val == nil then return 0 end
    local ok, result = pcall(function() return val + 0 end)
    return (ok and type(result) == "number") and result or 0
end

local function UpdateMMRData()
    local charKey = GetFullName()
    if not charKey or not PVPHUB_DB[charKey] then 
        return 
    end
    
    -- Initialize MMR tracking if it doesn't exist
    PVPHUB_DB[charKey].mmrData = PVPHUB_DB[charKey].mmrData or {}
    
    -- Get current season
    local currentSeason = C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason() or 0
    if currentSeason > 0 then
        PVPHUB_DB[charKey].mmrData.season = currentSeason
    end
    
    -- Get player GUID
    local playerGUID = UnitGUID("player")
    if not playerGUID then return end
    
    -- Use the same API as MMRTracker: GetScoreInfoByPlayerGuid
    local success, scoreInfo = pcall(C_PvP.GetScoreInfoByPlayerGuid, playerGUID)
    if success and scoreInfo then
        -- Get current active bracket
        local bracket = C_PvP.GetActiveMatchBracket and C_PvP.GetActiveMatchBracket()
        if bracket and PVPHUB_TO_MMR_BRACKET then
            -- Get current specialization
            local specIndex = GetSpecIndex()
            local currentSpecID = nil
            if specIndex then
                local success_spec, specID = pcall(GetSpecInfo, specIndex)
                if success_spec and specID then
                    currentSpecID = specID
                end
            end
            
            -- Find which PVPHUB key matches this bracket
            for pvphubKey, mmrBracketId in pairs(PVPHUB_TO_MMR_BRACKET) do
                if mmrBracketId == bracket then
                    local mmrValue = SafeN(scoreInfo.postmatchMMR) > 0 and SafeN(scoreInfo.postmatchMMR) or SafeN(scoreInfo.prematchMMR)
                    
                    if pvphubKey == "ratingShuffle" or pvphubKey == "ratingBlitz" then
                        -- Store MMR per spec for shuffle/blitz
                        PVPHUB_DB[charKey].mmrData[pvphubKey] = PVPHUB_DB[charKey].mmrData[pvphubKey] or {}
                        if currentSpecID and currentSpecID > 0 then
                            PVPHUB_DB[charKey].mmrData[pvphubKey][currentSpecID] = {
                                mmr = mmrValue,
                                rating = SafeN(scoreInfo.rating),
                                prematchMMR = SafeN(scoreInfo.prematchMMR),
                                postmatchMMR = SafeN(scoreInfo.postmatchMMR),
                                mmrChange = SafeN(scoreInfo.postmatchMMR) - SafeN(scoreInfo.prematchMMR),
                                ratingChange = SafeN(scoreInfo.ratingChange),
                                played = SafeN(scoreInfo.played),
                                won = SafeN(scoreInfo.won),
                                faction = SafeN(scoreInfo.faction),
                                lastUpdate = GetServerTime(),
                                specID = currentSpecID
                            }
                        end
                    else
                        -- Store single MMR for arenas (2v2/3v3).
                        -- The arena API (scoreInfo.prematchMMR / postmatchMMR) always returns 0
                        -- for 2v2/3v3; real team MMR is captured by TrackMMRChange via
                        -- GetBattlefieldTeamInfo. Only write here if we actually have a value
                        -- so we don't overwrite what TrackMMRChange already stored correctly.
                        if mmrValue > 0 then
                            PVPHUB_DB[charKey].mmrData[pvphubKey] = {
                                mmr = mmrValue,
                                rating = SafeN(scoreInfo.rating),
                                prematchMMR = SafeN(scoreInfo.prematchMMR),
                                postmatchMMR = SafeN(scoreInfo.postmatchMMR),
                                mmrChange = SafeN(scoreInfo.postmatchMMR) - SafeN(scoreInfo.prematchMMR),
                                ratingChange = SafeN(scoreInfo.ratingChange),
                                played = SafeN(scoreInfo.played),
                                won = SafeN(scoreInfo.won),
                                faction = SafeN(scoreInfo.faction),
                                lastUpdate = GetServerTime()
                            }
                        end
                    end
                    
                    -- Store MMR for the specific spec if we have a valid spec ID
                    if currentSpecID and mmrValue > 0 then
                        UpdateSpecMMRStorage(charKey, pvphubKey, currentSpecID, mmrValue)
                    end
                    
                    break
                end
            end
        end
    end
end

-- Lazy lookup table: "CLASSTOKEN|SpecName" → specID
-- Built once on first call; covers all specs without hard-coding IDs.
local _pvpSpecLookup = nil
local function GetSpecLookup()
    if _pvpSpecLookup then return _pvpSpecLookup end
    _pvpSpecLookup = {}
    for specID = 60, 1500 do
        local _si = GetCachedSpecInfo(specID)
        if _si and _si.classFile then
            _pvpSpecLookup[_si.classFile .. "|" .. _si.name] = specID
        end
    end
    return _pvpSpecLookup
end

-- Function to track MMR changes after matches (called by PVP_MATCH_COMPLETE)
-- eventWinner: winner value passed from the event payload (avoids GetBattlefieldWinner returning 4294967295)
local function TrackMMRChange(retryCount, eventWinner)
    retryCount = retryCount or 0
    
    local charKey = GetFullName()
    if not charKey or not PVPHUB_DB[charKey] then 
        -- Retry if this is first attempt
        if retryCount < 2 then
            C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
        end
        return 
    end
    
    -- Get player GUID for score info
    local playerGUID = UnitGUID("player")
    if not playerGUID then 
        -- Retry if this is first attempt
        if retryCount < 2 then
            C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
        end
        return 
    end
    
    -- Get active bracket.  After a fast lobby exit the player may already be in a
    -- new zone; fall back to the bracket snapshotted at PVP_MATCH_COMPLETE time.
    local bracket = (C_PvP.GetActiveMatchBracket and C_PvP.GetActiveMatchBracket())
                    or PVPHUB._lastMatchBracket

    if not bracket or not MMR_BRACKETS[bracket] then
        -- If we have no bracket at all, retrying will never help — give up.
        return
    end
    
    -- Map bracket to our key system
    local pvphubKey = nil
    for key, bracketId in pairs(PVPHUB_TO_MMR_BRACKET) do
        if bracketId == bracket then
            pvphubKey = key
            break
        end
    end
    
    
    if not pvphubKey then 
        return 
    end
    
    -- Get match info using MMRTracker method.
    -- Fall back to the scoreInfo snapshot when the player already left the instance.
    local usingSnapshot = false
    local success, scoreInfo = pcall(C_PvP.GetScoreInfoByPlayerGuid, playerGUID)
    if not success or not scoreInfo then
        if PVPHUB._pendingMatchScoreInfo then
            scoreInfo    = PVPHUB._pendingMatchScoreInfo
            usingSnapshot = true
        elseif PVPHUB._earlyExitScoreInfo then
            -- Late retry after an early-exit (opponent left): the initial call already
            -- consumed _pendingMatchScoreInfo via Guard 2, but saved a copy here so
            -- the PVP_RATED_STATS_UPDATE retry path can still record the match.
            scoreInfo    = PVPHUB._earlyExitScoreInfo
            usingSnapshot = true
        else
            -- Live API unavailable and no snapshot — retry up to twice
            if retryCount < 2 then
                C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
            else
                PVPHubPrint("|cffff8800[PVPHUB]|r Match not recorded — score data unavailable (disconnect/reload during match?).")
            end
            return
        end
    end
    -- Snapshot consumed; clear it so a later (normal) call does not reuse stale data.
    -- _pendingMatchRatingChange is NOT cleared here — Guard 2 (below) still needs it.
    PVPHUB._pendingMatchScoreInfo = nil
    
    -- Get current spec ID for this match
    local currentSpecID = PVPHUB_DB[charKey].specID or PVPHUB_DB[charKey].lastActiveSpecID or 0
    
    -- For arena brackets (2v2, 3v3), we track team MMR without changes
    local preMatchMMR = scoreInfo.prematchMMR or 0
    local postMatchMMR = scoreInfo.postmatchMMR or 0
    local currentRating = scoreInfo.rating or 0
    local teamMMR = 0
    local pendingTeammateSpecs = nil   -- filled for arena brackets only
    local pendingOpponentSpecs  = nil   -- filled for arena brackets only

    if bracket == 0 or bracket == 1 then -- 2v2 or 3v3
        -- Set faction for battlefield score (MMRTracker approach)
        if SetBattlefieldScoreFaction then
            pcall(SetBattlefieldScoreFaction, -1)
        end

        -- Get team info: teamName, oldTeamRating, newTeamRating, teamMMR
        local teamOk, teamName, oldTeamRating, newTeamRating, currentTeamMMR = pcall(GetBattlefieldTeamInfo, scoreInfo.faction or 0)
        if not teamOk then currentTeamMMR = nil end
        if currentTeamMMR and currentTeamMMR > 0 then
            teamMMR = currentTeamMMR
            -- For arenas, we track current team MMR without showing changes
            preMatchMMR = teamMMR
            postMatchMMR = teamMMR
            PVPHubPrint(string.format("|cff00ff00[PVPHUB]|r Team MMR: %d (no delta tracking)", teamMMR))

            -- Collect teammate and opponent specs from the post-match scoreboard
            local playerFaction = scoreInfo.faction or 0
            local numScores = GetNumBattlefieldScores and GetNumBattlefieldScores() or 0
            if numScores > 0 then
                local lookup = GetSpecLookup()
                for idx = 0, numScores - 1 do
                    local ok2, s = pcall(C_PvP.GetScoreInfo, idx)
                    -- Skip entries with no classToken (blank placeholder rows)
                    if ok2 and s and s.guid ~= playerGUID and s.classToken then
                        local sID = 0
                        if s.talentSpec and s.classToken then
                            sID = lookup[s.classToken .. "|" .. s.talentSpec] or 0
                        end
                        local entry = { specID = sID, name = s.name or "", classToken = s.classToken }
                        if s.faction == playerFaction then
                            pendingTeammateSpecs = pendingTeammateSpecs or {}
                            table.insert(pendingTeammateSpecs, entry)
                        else
                            pendingOpponentSpecs = pendingOpponentSpecs or {}
                            table.insert(pendingOpponentSpecs, entry)
                        end
                    end
                end
            end
        elseif usingSnapshot then
            -- Player left the lobby before the timer fired; live battlefield APIs
            -- are gone.  Use scoreInfo's own pre/post MMR — teamMMR stays 0.
            -- Spec collection is unavailable but the match result is still valid.
            PVPHubPrint("|cffaaaaaa[PVPHUB]|r Team MMR unavailable (left lobby early); match still recorded.")
        else
            -- Live data not yet available and no snapshot — retry
            if retryCount < 2 then
                C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
            end
            return
        end
    end
    
    -- Initialize match history if needed
    PVPHUB_DB[charKey].mmrHistory = PVPHUB_DB[charKey].mmrHistory or {}
    PVPHUB_DB[charKey].mmrHistory[pvphubKey] = PVPHUB_DB[charKey].mmrHistory[pvphubKey] or {}
    
    -- Create match record with proper MMR handling
    if bracket == 0 or bracket == 1 then -- 2v2 or 3v3 arenas
        if teamMMR == 0 then
            -- Retry if this is first attempt
            if retryCount < 2 then
                C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
            end
            return
        end
    else
        -- For Solo Shuffle/Blitz: PVP_MATCH_COMPLETE fires after EACH of the 6 rounds,
        -- but rating and MMR only update after the full set completes.
        -- Guard 1: both MMR values are zero → data not ready yet, retry.
        if preMatchMMR == 0 and postMatchMMR == 0 then
            if retryCount < 2 then
                C_Timer.After(1, function() TrackMMRChange(retryCount + 1, eventWinner) end)
            end
            return
        end
        -- Guard 2 (Solo Shuffle only): ratingChange == 0 on an intermediate round (1-5).
        -- C_PvP.IsRatedSoloShuffle() is true only during an active Solo Shuffle set,
        -- so this guard only fires for Shuffle, not Blitz.
        local isSoloShuffle = C_PvP.IsRatedSoloShuffle and C_PvP.IsRatedSoloShuffle()
        -- Prefer the ratingChange captured at PVP_MATCH_COMPLETE time: Blizzard's own UI
        -- reads GetScoreInfoByPlayerGuid with no delay, confirming it is authoritative then.
        -- The live API re-called here at +0.5s can return stale 0 after zone transition.
        local effectiveRatingChange = PVPHUB._pendingMatchRatingChange or (scoreInfo.ratingChange or 0)
        PVPHUB._pendingMatchRatingChange = nil
        if isSoloShuffle and effectiveRatingChange == 0 then
            -- Exception: PVP_RATED_STATS_UPDATE already fired and confirmed this is the
            -- final round (fast path). _shuffleFreshRounds is set with round W/L data.
            -- Don't skip — fall through so the record is created and the data consumed.
            if not PVPHUB._shuffleFreshRounds then
                if PVPHUB._shuffleLobbyActive then
                    -- Lobby is active — this is an intermediate round OR an early exit
                    -- (opponent left before all 6 rounds). Save scoreInfo so that when
                    -- PVP_RATED_STATS_UPDATE fires late and retries TrackMMRChange,
                    -- it can still build the match record even though _pendingMatchScoreInfo
                    -- will already be nil by then.
                    PVPHUB._earlyExitScoreInfo = scoreInfo
                else
                    -- No active lobby: this is a genuine disconnect/reload mid-match.
                    local _snapPlayed = GetPreLobbySnapshot(charKey)
                    if _snapPlayed == nil then
                        PVPHubPrint("|cffff8800[PVPHUB]|r Match not recorded — rating data unavailable (disconnect/reload during match?).")
                    end
                end
                return
            end
        end
    end
    
    local matchData = {
        timestamp = GetServerTime(),
        bracket = bracket,
        bracketName = MMR_BRACKETS[bracket],
        preMatchMMR = preMatchMMR,
        postMatchMMR = postMatchMMR,
        -- Use scoreInfo.mmrChange directly (native API field, added 10.1.0) rather
        -- than recomputing; fall back to manual calculation for older clients.
        mmrChange = SafeN(scoreInfo.mmrChange) ~= 0 and SafeN(scoreInfo.mmrChange) or (postMatchMMR - preMatchMMR),
        rating = scoreInfo.rating or 0,
        ratingChange = scoreInfo.ratingChange or 0,
        -- winner comes from the event payload passed in; avoids GetBattlefieldWinner()
        -- which can return 4294967295 (0xFFFFFFFF) for Shuffle intermediate rounds.
        winner = eventWinner or 0,
        -- playerFaction lets the tooltip determine W/L when ratingChange==0
        -- (e.g. floor-protection loss: CR stays at 0 but the player still lost).
        playerFaction = scoreInfo.faction or 0,
        season = C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason() or 0,
        specID = currentSpecID,
        teammateSpecs  = pendingTeammateSpecs,   -- nil for non-arena; {specID, name} list for 2v2/3v3
        opponentSpecs  = pendingOpponentSpecs,    -- nil for non-arena; {specID, name} list for 2v2/3v3
    }
    
    -- Add to history (retained for the whole current season, see below)
    if pvphubKey == "ratingShuffle" and PVPHUB._shuffleRecordedThisLobby then
        return  -- retry and original timer both reached here; only record once
    end
    if pvphubKey == "ratingShuffle" then
        PVPHUB._shuffleRecordedThisLobby = true
        PVPHUB._earlyExitScoreInfo = nil  -- consumed; prevent stale reuse in next lobby
    end
    table.insert(PVPHUB_DB[charKey].mmrHistory[pvphubKey], matchData)
    local history = PVPHUB_DB[charKey].mmrHistory[pvphubKey]
    -- Season-aware retention: entries are appended in chronological order, so any
    -- stale season only ever sits at the front. Drop those instead of capping by
    -- count, so the full current season survives regardless of match volume.
    -- 7.0: copied into the season archive first (modules/seasons.lua).
    if history[1] and history[1].season ~= matchData.season and PVPHUB.Seasons then
        PVPHUB.Seasons.SaveHistory(charKey)
    end
    while history[1] and history[1].season ~= matchData.season do
        table.remove(history, 1)
    end

    -- Live-refresh the Season tab if it's the one currently on screen, so a
    -- match that just finished shows up immediately instead of needing a
    -- tab-switch to force a re-render. Cheap: only fires right after a match
    -- is recorded, and only rebuilds anything if that tab is actually visible.
    if PVPHUB.window and PVPHUB.window:IsShown() and PVPHUB.window.currentTab == "stats"
       and PVPHUB.window.statsFrame and PVPHUB.window.RenderStatsFor then
        PVPHUB.window.RenderStatsFor()
    end

    -- For arena brackets: re-collect specs after a delay in case some entries had
    -- no classToken at record time. Retries up to 3x until expected counts are met.
    -- Expected: 2v2 → 1 teammate + 2 opponents; 3v3 → 2 teammates + 3 opponents
    if bracket == 0 or bracket == 1 then
        local expectedOpps      = (bracket == 0) and 2 or 3
        local expectedTeammates = (bracket == 0) and 1 or 2
        local capturedFaction   = scoreInfo.faction or 0
        local function TryPatchSpecs(attempt)
            local hist = PVPHUB_DB[charKey] and PVPHUB_DB[charKey].mmrHistory
                         and PVPHUB_DB[charKey].mmrHistory[pvphubKey]
            if not hist or #hist == 0 then return end
            local record = hist[#hist]
            if not record.timestamp or (GetServerTime() - record.timestamp) > 90 then return end
            -- MUST reset faction filter to -1 (all) before querying scores.
            -- GetNumBattlefieldScores respects the active faction filter; by the time this
            -- deferred function fires the game may have reset it to show only one team,
            -- causing us to see 0 opponents and never patch the missing dead player.
            if SetBattlefieldScoreFaction then SetBattlefieldScoreFaction(-1) end
            local numScores = GetNumBattlefieldScores and GetNumBattlefieldScores() or 0
            if numScores == 0 then return end
            local lookup = GetSpecLookup()
            local newTeammates, newOpponents = {}, {}
            for idx = 0, numScores - 1 do
                local ok2, s = pcall(C_PvP.GetScoreInfo, idx)
                -- Use GUID prefix to identify real players (not blank placeholder rows).
                -- Do NOT gate on s.classToken here – a player who died early can have a
                -- valid GUID but a nil classToken for several seconds after the match.
                if ok2 and s and s.guid ~= playerGUID
                        and type(s.guid) == "string" and s.guid:sub(1, 7) == "Player-" then
                    local sID = 0
                    if s.talentSpec and s.classToken then
                        sID = lookup[s.classToken .. "|" .. s.talentSpec] or 0
                    end
                    local entry = { specID = sID, name = s.name or "", classToken = s.classToken }
                    if s.faction == capturedFaction then
                        table.insert(newTeammates, entry)
                    else
                        table.insert(newOpponents, entry)
                    end
                end
            end
            if #newTeammates > 0 then record.teammateSpecs = newTeammates end
            if #newOpponents > 0 then record.opponentSpecs = newOpponents end
            -- Retry if counts are still short OR if any slot is still missing its classToken
            -- (can happen for players who died early – their entry stays in the scoreboard
            -- but classToken may be nil until the server finishes populating the data).
            local allFull = true
            for _, e in ipairs(newOpponents) do
                if not e.classToken or e.classToken == "" then allFull = false; break end
            end
            for _, e in ipairs(newTeammates) do
                if not e.classToken or e.classToken == "" then allFull = false; break end
            end
            local stillMissing = (#newOpponents < expectedOpps)
                               or (#newTeammates < expectedTeammates)
                               or not allFull
            if stillMissing and attempt < 3 then
                local delay = attempt == 1 and 2 or 4
                C_Timer.After(delay, function() TryPatchSpecs(attempt + 1) end)
            end
        end
        C_Timer.After(0.8, function() TryPatchSpecs(1) end)
    end
    
    -- For Solo Shuffle: attach per-lobby round W/L to the match record.
    -- Priority order:
    --   1) _shuffleFreshRounds: PVP_RATED_STATS_UPDATE already fired and pre-computed
    --      the delta (fast-server path where the event beats this +0.5s timer).
    --   2) Direct API read: server responded between PVP_MATCH_COMPLETE and now.
    --   3) Deferred: _pendingShuffleRoundCompute was pre-armed at PVP_MATCH_COMPLETE;
    --      PVP_RATED_STATS_UPDATE will patch hist[#hist] when server data arrives.
    if pvphubKey == "ratingShuffle" then
        if PVPHUB._shuffleFreshRounds then
            matchData.roundsWon  = PVPHUB._shuffleFreshRounds.won
            matchData.roundsLost = PVPHUB._shuffleFreshRounds.lost
            PVPHUB._shuffleFreshRounds = nil
            PVPHUB._pendingShuffleRoundCompute = false
            PVPHUB._shuffleLobbyActive = false
            ClearPreLobbySnapshot(charKey)
        else
            local nowPlayed = select(12, GetPersonalRatedInfo(7)) or 0
            local nowWon    = select(13, GetPersonalRatedInfo(7)) or 0
            local preLobbyPlayed, preLobbyWon = GetPreLobbySnapshot(charKey)
            local roundsPlayed = math.max(0, nowPlayed - (preLobbyPlayed or 0))
            local roundsWon    = math.max(0, nowWon    - (preLobbyWon    or 0))
            local roundsLost   = math.max(0, roundsPlayed - roundsWon)
            if roundsPlayed >= 1 and roundsPlayed <= 6 then
                matchData.roundsWon  = roundsWon
                matchData.roundsLost = roundsLost
                PVPHUB._pendingShuffleRoundCompute = false
                PVPHUB._shuffleLobbyActive = false
                ClearPreLobbySnapshot(charKey)
            end
            -- If still out of range, _pendingShuffleRoundCompute stays true (pre-armed
            -- at PVP_MATCH_COMPLETE) and PVP_RATED_STATS_UPDATE patches hist[#hist].
        end
    end
    
    -- Single success message
    PVPHubPrint("|cff00ff00[PVPHUB]|r Match recorded!")
    
    -- Update current MMR data for tooltips - STORE PER SPEC for Solo Shuffle/Blitz
    PVPHUB_DB[charKey].mmrData = PVPHUB_DB[charKey].mmrData or {}
    
    if pvphubKey == "ratingShuffle" or pvphubKey == "ratingBlitz" then
        -- Store MMR per spec (like ratings)
        PVPHUB_DB[charKey].mmrData[pvphubKey] = PVPHUB_DB[charKey].mmrData[pvphubKey] or {}
        if currentSpecID and currentSpecID > 0 then
            PVPHUB_DB[charKey].mmrData[pvphubKey][currentSpecID] = {
                mmr = postMatchMMR,  -- Use postMatchMMR directly instead of scoreInfo
                rating = scoreInfo.rating or 0,
                prematchMMR = preMatchMMR,
                postmatchMMR = postMatchMMR,
                mmrChange = matchData.mmrChange,
                ratingChange = scoreInfo.ratingChange or 0,
                lastUpdate = GetServerTime(),
                specID = currentSpecID
            }
            -- Update lastKnownMMR for tooltip compatibility
            if postMatchMMR and postMatchMMR > 0 then
                UpdateSpecMMRStorage(charKey, pvphubKey, currentSpecID, postMatchMMR)
            end
        end
    else
        -- Store single MMR for arenas (2v2/3v3)
        PVPHUB_DB[charKey].mmrData[pvphubKey] = {
            mmr = postMatchMMR,  -- Use postMatchMMR directly instead of scoreInfo
            rating = scoreInfo.rating or 0,
            prematchMMR = preMatchMMR,
            postmatchMMR = postMatchMMR,
            mmrChange = matchData.mmrChange,
            ratingChange = scoreInfo.ratingChange or 0,
            lastUpdate = GetServerTime(),
            specID = currentSpecID
        }
        -- Update lastKnownMMR for tooltip compatibility
        if currentSpecID and postMatchMMR and postMatchMMR > 0 then
            UpdateSpecMMRStorage(charKey, pvphubKey, currentSpecID, postMatchMMR)
        end
    end
    
    -- Show the new match in whichever windows are open. (This used to check
    -- PVPHUB_CompactModeFrame / RefreshCompactModeContent, neither of which
    -- exists, so the compact window was never refreshed from here.)
    PVPHUB_RefreshUI()
end

-- Helper function to get win/loss statistics for a bracket from Blizzard API
local function GetWinLossStats(charKey, bracketKey, specID)
    local currentCharKey = GetFullName()
    local currentSeason  = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0

    -- ── Helper: read from bracketStats with optional season validation ──────
    local function FromBracketStats(data)
        local bs = data and data.bracketStats and data.bracketStats[bracketKey]
        if not bs then return nil end
        -- Per-spec lookup for Shuffle/Blitz (bracketStats[key] is keyed by specID)
        if specID then
            bs = type(bs) == "table" and bs[specID] or nil
            if not bs then return nil end
        end
        -- Season guard: ignore data from a different PvP season.
        if currentSeason > 0 and bs.season and bs.season ~= currentSeason then
            return nil  -- stale season — caller should return 0,0,0
        end
        local w = bs.won  or 0
        local l = bs.lost or 0
        local t = w + l
        return w, l, t > 0 and (w / t * 100) or 0
    end

    -- ── Helper: read from legacy wlData with optional season validation ─────
    local function FromWLData(data)
        local wd = data and data.wlData and data.wlData[bracketKey]
        if not wd then return nil end
        if currentSeason > 0 and wd.season and wd.season ~= currentSeason then
            return nil  -- stale season
        end
        return wd.wins or 0, wd.losses or 0, wd.winrate or 0
    end

    -- ── Current character ────────────────────────────────────────────────────
    if charKey == currentCharKey then
        -- When the server has confirmed fresh data, bracketStats is authoritative.
        -- pvp_tracking.lua writes bracketStats BEFORE this function is called
        -- (its PVP_RATED_STATS_UPDATE handler fires first, then ours).
        if PVPHUB._pvpCacheReady then
            local w, l, wr = FromBracketStats(PVPHUB_DB[charKey])
            if w then return w, l, wr end
        end

        -- Live API only gives the CURRENT spec's data — skip it for inactive specs.
        if specID then
            local curSpec = PVPHUB_DB[charKey] and (PVPHUB_DB[charKey].specID or PVPHUB_DB[charKey].lastActiveSpecID)
            if specID ~= curSpec then return 0, 0, 0 end
        end

        -- Cache not ready or bracketStats missing — fall back to live API.
        -- This path is used during the brief window before PVP_RATED_STATS_UPDATE
        -- fires; the result is display-only and will be overwritten once cache is ready.
        local bracketConfig = {
            rating2v2    = { apiIndex = 1, winsIndex = 5,  totalIndex = 4  },
            rating3v3    = { apiIndex = 2, winsIndex = 5,  totalIndex = 4  },
            ratingRBG    = { apiIndex = 4, winsIndex = 5,  totalIndex = 4  },
            ratingShuffle = { apiIndex = 7, winsIndex = 13, totalIndex = 12 },
            ratingBlitz  = { apiIndex = 9, winsIndex = 5,  totalIndex = 4  },
        }
        local config = bracketConfig[bracketKey]
        if not config then return 0, 0, 0 end
        local wins  = select(config.winsIndex,  GetPersonalRatedInfo(config.apiIndex)) or 0
        local total = select(config.totalIndex, GetPersonalRatedInfo(config.apiIndex)) or 0
        if total == 0 then return 0, 0, 0 end
        return wins, total - wins, (wins / total) * 100
    end

    -- ── Alt characters ───────────────────────────────────────────────────────
    -- bracketStats is the primary source because it stores the season number.
    -- Fall back to wlData (older format, may lack season field).
    local charData = PVPHUB_DB[charKey]
    if charData then
        local w, l, wr = FromBracketStats(charData)
        if w ~= nil then return w, l, wr end
        w, l, wr = FromWLData(charData)
        if w ~= nil then return w, l, wr end
    end
    return 0, 0, 0
end

-- ============================================================
-- Stats tab data helpers (season recap)
-- Pure read functions over PVPHUB_DB — no side effects, safe to call for any
-- stored character (not just the logged-in one).
-- ============================================================

-- Summarizes one bracket's season performance for a character, collapsing
-- Shuffle/Blitz's per-spec bracketStats tables into a single season total.
-- Returns nil if there's no data (or only stale, prior-season data).
local function GetBracketSeasonSummary(charKey, bracketKey)
    local data = PVPHUB_DB and PVPHUB_DB[charKey]
    local bs = data and data.bracketStats and data.bracketStats[bracketKey]
    if not bs then return nil end
    local currentSeason = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0

    if bracketKey == "ratingShuffle" or bracketKey == "ratingBlitz" then
        local summary, mostRecent, mostRecentTime = nil, nil, -1
        for _, spec in pairs(bs) do
            if type(spec) == "table" and (currentSeason == 0 or not spec.season or spec.season == currentSeason) then
                summary = summary or { played = 0, won = 0, lost = 0, seasonBest = 0 }
                summary.played     = summary.played + (spec.played or 0)
                summary.won        = summary.won + (spec.won or 0)
                summary.lost       = summary.lost + (spec.lost or 0)
                summary.seasonBest = math.max(summary.seasonBest, spec.seasonBest or 0)
                if (spec.lastUpdated or 0) > mostRecentTime then
                    mostRecentTime = spec.lastUpdated or 0
                    mostRecent = spec
                end
            end
        end
        if not summary then return nil end
        summary.rating = mostRecent and mostRecent.rating or 0
        return summary
    end

    if currentSeason > 0 and bs.season and bs.season ~= currentSeason then
        return nil
    end
    return {
        played     = bs.played or 0,
        won        = bs.won or 0,
        lost       = bs.lost or 0,
        seasonBest = bs.seasonBest or 0,
        rating     = bs.rating or 0,
        ranking    = bs.ranking,
    }
end

-- ============================================================
-- PVPHUB Custom Rating Tooltip
-- Replaces GameTooltip for rating card hover tooltips so we
-- get exact 3-column alignment in the match history section.
-- ============================================================

-- Class icon fallback for when spec lookup fails
local _classIconNames = {
    WARRIOR="Warrior", PALADIN="Paladin", HUNTER="Hunter", ROGUE="Rogue",
    PRIEST="Priest", DEATHKNIGHT="DeathKnight", SHAMAN="Shaman", MAGE="Mage",
    WARLOCK="Warlock", MONK="Monk", DRUID="Druid", DEMONHUNTER="DemonHunter",
    EVOKER="Evoker",
}
local function GetSpecOrClassIcon(specID, classToken)
    if specID and specID > 0 then
        local _si = GetCachedSpecInfo(specID)
        if _si and _si.icon then return _si.icon end
    end
    if classToken and _classIconNames[classToken] then
        return "Interface\\Icons\\ClassIcon_" .. _classIconNames[classToken]
    end
end

-- ============================================================
-- Season tab data helpers — file scope (not nested in CreateStatsFrame) so
-- they're available as plain upvalues to the Stats tab's RenderSeasonOverview
-- (built lazily, widgets only).
-- ============================================================

-- Icon paths reused from COLUMN_HEADERS (line ~710) — already proven to
-- render correctly elsewhere in this addon's Characters tab, unlike the
-- guessed paths this card list originally shipped with (Solo Shuffle's
-- in particular didn't exist and rendered blank).
local BRACKET_META = {
    { key = "rating2v2",     label = "2v2 Arena",            color = {0.65, 0.20, 0.20}, icon = "Interface\\Icons\\achievement_arena_2v2_1" },
    { key = "rating3v3",     label = "3v3 Arena",            color = {0.20, 0.45, 0.65}, icon = "Interface\\Icons\\achievement_arena_3v3_1" },
    { key = "ratingRBG",     label = "Rated Battlegrounds",  color = {0.20, 0.55, 0.25}, icon = "Interface\\Icons\\achievement_pvp_a_15" },
    { key = "ratingShuffle", label = "Solo Shuffle",         color = {0.55, 0.30, 0.65}, icon = "Interface\\Icons\\ability_dualwield" },
    { key = "ratingBlitz",   label = "Blitz",                color = {0.65, 0.50, 0.10}, icon = "Interface\\Icons\\achievement_bg_killxenemies_generalsroom" },
}

-- Season title achievements (Legend/Strategist/Gladiator) — mirrors the IDs
-- tracked in modules/pvp_tracking.lua's TITLE_ACHIEVEMENTS. Reuses each
-- title's parent bracket's color/icon so the cards read as a family with
-- the per-bracket cards below them.
-- Render order (left-to-right in the Season tab's tile row): Gladiator,
-- Legend, Strategist.
--
-- reqTemplate is hardcoded rather than read live from GetAchievementInfo's
-- description field: that field is unreliable right after login/reload
-- (WoW doesn't always have it cached until the Blizzard Achievement UI has
-- been opened once this session), so the tooltip would silently show
-- nothing. The template only hardcodes the stable wording ("Win N games
-- while at Elite rank during <season>") — the win count (%d) and season
-- name (%s) are filled in live from tp.required and GetSeasonDisplayName,
-- both of which are already fetched reliably elsewhere in this file.
-- rewardText per title, all confirmed via in-game screenshots. Gladiator's
-- mount ("Galactic Gladiator's Goredrake") is a SEPARATE achievement, not a
-- reward of this one — this one only grants the title — so it's
-- deliberately not mentioned here. Legend/Strategist each grant a pennant
-- + title from their single achievement.
local TITLE_META = {
    { key = "gladiator",  name = "Gladiator",  bracketKey = "rating3v3",     color = {0.20, 0.45, 0.65}, icon = "Interface\\Icons\\achievement_arena_3v3_1",
      reqTemplate = "Win %d 3v3 games while at Elite rank during %s.",
      rewardText  = "Seasonal Character Title: Gladiator" },
    { key = "legend",     name = "Legend",     bracketKey = "ratingShuffle", color = {0.55, 0.30, 0.65}, icon = "Interface\\Icons\\ability_dualwield",
      reqTemplate = "Win %d Rated Solo Shuffle rounds while at Elite rank during %s.",
      rewardText  = "Pennant & Seasonal Character Title" },
    { key = "strategist", name = "Strategist", bracketKey = "ratingBlitz",   color = {0.65, 0.50, 0.10}, icon = "Interface\\Icons\\achievement_bg_killxenemies_generalsroom",
      reqTemplate = "Win %d Rated Battleground Blitz matches while at Elite rank during %s.",
      rewardText  = "Pennant & Seasonal Character Title" },
}

local TITLE_META_BY_BRACKET = {}
for _, m in ipairs(TITLE_META) do TITLE_META_BY_BRACKET[m.bracketKey] = m end

-- Human-readable season name for the number C_PvP.GetUIDisplaySeason()
-- returns, which counts per expansion (1, 2, ...): "<expansion> Season N",
-- e.g. "Midnight Season 2", with the expansion name from the game's own
-- strings. expansionLevel is the expansion the season belongs to (default:
-- the current one). A name set with /pvphub seasonlabel wins. The Season tab
-- used to save the live season's name as "Midnight Season 1" the first time
-- it was opened, which named Season 2 that way for anyone who first opened
-- it in Season 2; that is no longer saved, and the old value is ignored.
local function GetSeasonDisplayName(rawSeason, expansionLevel)
    if not rawSeason or rawSeason <= 0 then return nil end
    local custom = PVPHUB_SETTINGS.seasonLabels and PVPHUB_SETTINGS.seasonLabels[rawSeason]
    if custom and custom ~= "Midnight Season 1" then return custom end
    local level = expansionLevel
        or (GetServerExpansionLevel and GetServerExpansionLevel())
        or (GetExpansionLevel and GetExpansionLevel())
    local expansion = level and _G["EXPANSION_NAME" .. level]
    if expansion then return expansion .. " Season " .. rawSeason end
    return "Season " .. rawSeason
end

-- Builds the plain-text requirement line for a title tile/tooltip from its
-- template + the live required count + the live season label. Returns nil
-- if the required count hasn't synced yet (tile/tooltip just omits the line).
local function GetTitleRequirementText(meta, tp)
    if not meta.reqTemplate or not tp or not tp.required or tp.required <= 0 then return nil end
    local rawSeason  = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
    local seasonName = GetSeasonDisplayName(rawSeason) or "this season"
    return string.format(meta.reqTemplate, tp.required, seasonName)
end

-- The card view's info panel shows the same titles per character (modules/cards.lua)
PVPHUB._TITLE_META              = TITLE_META
PVPHUB._GetTitleRequirementText = GetTitleRequirementText

-- True if this character has any rated PvP data recorded for the current
-- season in at least one bracket — used to keep alts that were only ever
-- tracked for currency/gold (or never queued rated PvP at all) out of the
-- Stats tab's character picker.
local function CharacterHasStatsData(charKey)
    for _, meta in ipairs(BRACKET_META) do
        local summary = GetBracketSeasonSummary(charKey, meta.key)
        if summary and (summary.played or 0) > 0 then
            return true
        end
    end
    return false
end

-- Character picker: any stored, non-hidden character that actually has
-- season PvP data (mirrors the Characters tab's own hidden-character
-- filtering for consistency).
local function GetStatsCharacterList()
    local list = {}
    for char, cdata in pairs(PVPHUB_DB) do
        if type(cdata) == "table" and not IsCharacterHidden(char) and CharacterHasStatsData(char) then
            table.insert(list, char)
        end
    end
    local currentChar = GetFullName()
    table.sort(list, function(a, b)
        if a == currentChar then return true end
        if b == currentChar then return false end
        return a < b
    end)
    return list
end
-- The Season tab (modules/season_tab.lua) counts the same characters
PVPHUB._GetStatsCharacterList = GetStatsCharacterList
PVPHUB._BRACKET_META          = BRACKET_META

-- Aggregates each season title's progress across every tracked character:
-- if any character already earned it, surface that character + earn date;
-- otherwise surface whichever character is closest, so a multi-alt player
-- instantly knows who to keep queuing on. Returns [titleKey] = {
--   required, current, closestChar,
--   earned, earnedChar, earnedDate ("MM/DD/YYYY")
-- }.
local function BuildTitleProgressData(charList)
    local result = {}
    for _, meta in ipairs(TITLE_META) do
        local entry = { current = 0, required = 0 }
        for _, charKey in ipairs(charList) do
            local tp = PVPHUB_DB[charKey] and PVPHUB_DB[charKey].titleProgress and PVPHUB_DB[charKey].titleProgress[meta.key]
            if tp and tp.required and tp.required > 0 then
                entry.required = tp.required
                if tp.completed and not entry.earned then
                    entry.earned     = true
                    entry.earnedChar = charKey
                    if tp.earnedMonth and tp.earnedDay and tp.earnedYear then
                        -- GetAchievementInfo's year is 2-digit (e.g. 26 for 2026).
                        local fullYear = tp.earnedYear < 100 and (2000 + tp.earnedYear) or tp.earnedYear
                        entry.earnedDate = string.format("%02d/%02d/%04d", tp.earnedMonth, tp.earnedDay, fullYear)
                    end
                elseif not entry.earned and tp.current > entry.current then
                    entry.current     = tp.current
                    entry.closestChar = charKey
                end
            end
        end
        result[meta.key] = entry
    end
    return result
end

-- --------------------------------------------------------------------------
-- Floating title tracker — a small, borderless, movable overlay showing
-- progress for whichever Season Titles the user has ticked "track" on (see
-- the checkbox on each tile in AddTitleProgressTiles). Deliberately kept
-- minimal (no toolbar, no close button, no border) so it reads as a subtle
-- HUD element rather than another window — drag the background to move it.
-- Auto-hides itself when no titles are tracked instead of exposing a
-- separate show/hide control.
-- --------------------------------------------------------------------------
function PVPHUB:UpdateTitleTracker()
    PVPHUB_SETTINGS.trackedTitles = PVPHUB_SETTINGS.trackedTitles or {}
    local tracked = PVPHUB_SETTINGS.trackedTitles

    local activeMetas = {}
    for _, meta in ipairs(TITLE_META) do
        if tracked[meta.key] then table.insert(activeMetas, meta) end
    end

    if #activeMetas == 0 then
        if PVPHUB.titleTracker then PVPHUB.titleTracker:Hide() end
        return
    end

    if not PVPHUB.titleTracker then
        local t = CreateFrame("Frame", "PVPHUBTitleTracker", UIParent, "BackdropTemplate")
        t:SetFrameStrata("MEDIUM")
        t:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", tile = false })
        t:SetBackdropColor(0.05, 0.05, 0.08, 0.55)
        t:SetMovable(true)
        t:EnableMouse(true)
        t:RegisterForDrag("LeftButton")
        t:SetClampedToScreen(true)
        t:SetScript("OnDragStart", t.StartMoving)
        t:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            local point, _, relativePoint, x, y = self:GetPoint()
            PVPHUB_SETTINGS.titleTrackerPos = { point = point, relativePoint = relativePoint, x = x, y = y }
        end)

        if PVPHUB_SETTINGS.titleTrackerPos then
            local pos = PVPHUB_SETTINGS.titleTrackerPos
            t:SetPoint(pos.point or "CENTER", UIParent, pos.relativePoint or "CENTER", pos.x or 0, pos.y or 250)
        else
            t:SetPoint("CENTER", UIParent, "CENTER", 0, 250)
        end

        t.rowPool = {} -- persistent widgets, updated in place — see below
        PVPHUB.titleTracker = t

        -- Poll while shown instead of relying solely on the SaveTitleProgress
        -- hook: that only fires for the normal live-progress path, so
        -- anything that writes titleProgress a different way (the /pvphub
        -- test dummy data, a DB restore, etc.) would otherwise leave the
        -- overlay showing stale numbers until something else happened to
        -- trigger a rebuild. Rows are pooled (below), so this doesn't create
        -- any new frames/textures on each tick — only Set* calls on widgets
        -- that already exist.
        C_Timer.NewTicker(2, function()
            if PVPHUB.titleTracker and PVPHUB.titleTracker:IsShown() then
                PVPHUB:UpdateTitleTracker()
            end
        end)
    end

    local t = PVPHUB.titleTracker
    local WIDTH, ROW_H, ROW_GAP, PAD = 176, 28, 6, 8
    local overview = BuildTitleProgressData(GetStatsCharacterList())

    for i, meta in ipairs(activeMetas) do
        local tp = overview[meta.key] or { current = 0, required = 0 }
        local row = t.rowPool[i]

        if not row then
            row = CreateFrame("Frame", nil, t)
            row:SetSize(WIDTH - PAD * 2, ROW_H)

            row.icon = row:CreateTexture(nil, "ARTWORK")
            row.icon:SetSize(14, 14)
            row.icon:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
            row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

            row.label = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            row.label:SetPoint("LEFT", row.icon, "RIGHT", 5, 0)
            RegisterTrackedFont(row.label, 11, "OUTLINE")
            row.label:SetTextColor(0.85, 0.85, 0.85, 1)

            row.value = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            row.value:SetPoint("RIGHT", row, "RIGHT", 0, 0)
            RegisterTrackedFont(row.value, 11, "OUTLINE")

            row.barBG = row:CreateTexture(nil, "ARTWORK")
            row.barBG:SetHeight(3)
            row.barBG:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
            row.barBG:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
            row.barBG:SetTexture("Interface\\Buttons\\WHITE8x8")
            row.barBG:SetVertexColor(1, 1, 1, 0.12)

            row.barFill = row:CreateTexture(nil, "ARTWORK", nil, 1)
            row.barFill:SetHeight(3)
            row.barFill:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
            row.barFill:SetTexture("Interface\\Buttons\\WHITE8x8")

            -- Static handlers read row.meta/row.tp/row.progressChar (kept
            -- current below) instead of closing over per-update locals, so
            -- refreshing never has to re-assign a new closure either.
            row:EnableMouse(true)
            row:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_TOP")
                GameTooltip:ClearLines()
                GameTooltip:AddLine(self.meta.name, 1, 0.82, 0)
                if self.progressChar then
                    local charData = PVPHUB_DB[self.progressChar]
                    local classColor = charData and RAID_CLASS_COLORS[charData.class]
                    local coloredName = (classColor and classColor.colorStr)
                        and ("|c" .. classColor.colorStr .. self.progressChar .. "|r") or self.progressChar
                    GameTooltip:AddLine((self.tp.earned and "Earned on: " or "Progress on: ") .. coloredName, 0.9, 0.9, 0.9)
                else
                    GameTooltip:AddLine("No progress yet", 0.6, 0.6, 0.6)
                end
                GameTooltip:Show()
            end)
            row:SetScript("OnLeave", function() GameTooltip:Hide() end)

            t.rowPool[i] = row
        end

        row:ClearAllPoints()
        row:SetPoint("TOP", t, "TOP", 0, -PAD - (i - 1) * (ROW_H + ROW_GAP))
        row.icon:SetTexture(meta.icon)
        row.label:SetText(meta.name)
        -- The row shows account-wide best progress (same aggregation as the
        -- Season tab tiles); OnEnter reads these to name WHICH character
        -- it's coming from, rather than cluttering the row itself.
        row.meta, row.tp = meta, tp
        row.progressChar = tp.earned and tp.earnedChar or tp.closestChar

        if tp.earned then
            row.value:SetTextColor(1, 0.82, 0, 1)
            row.value:SetText("Earned!")
            row.barFill:SetWidth(row:GetWidth())
            row.barFill:SetVertexColor(1, 0.82, 0, 0.9)
        else
            local required = (tp.required and tp.required > 0) and tp.required or 1
            local current  = math.min(tp.current or 0, required)
            row.value:SetTextColor(1, 1, 1, 1)
            row.value:SetText(current .. "/" .. ((tp.required and tp.required > 0) and tp.required or "?"))
            local pct = current / required
            row.barFill:SetWidth(math.max(0.5, row:GetWidth() * pct))
            row.barFill:SetVertexColor(meta.color[1], meta.color[2], meta.color[3], 0.95)
        end

        row:Show()
    end

    -- Hide (but keep pooled for reuse) any rows left over from a previously
    -- larger tracked set.
    for i = #activeMetas + 1, #t.rowPool do
        t.rowPool[i]:Hide()
    end

    t:SetSize(WIDTH, PAD * 2 + #activeMetas * ROW_H + (#activeMetas - 1) * ROW_GAP)
    t:Show()
end

-- Pure data computation, no widgets — aggregates every tracked
-- character/bracket into one dashboard-shaped table for the Stats tab's
-- live, current-season render.
local function BuildSeasonOverviewData(charList)
    local totalGames, totalWon, totalLost = 0, 0, 0
    local bracketTotals = {}
    local bestRating, bestRatingChar, bestRatingBracket = 0, nil, nil
    local classRosterCounts = {}   -- [classToken] = # active characters
    local classRosterChars  = {}   -- [classToken] = { charKey, ... }
    local classGameCounts   = {}   -- [classToken] = weighted games played
    local specGameCounts    = {}   -- [specID]     = weighted games played

    for _, charKey in ipairs(charList) do
        local charHadGames = false
        local charData = PVPHUB_DB[charKey]

        for _, meta in ipairs(BRACKET_META) do
            local summary = GetBracketSeasonSummary(charKey, meta.key)
            if summary and (summary.played or 0) > 0 then
                charHadGames = true
                totalGames = totalGames + summary.played
                totalWon   = totalWon + summary.won
                totalLost  = totalLost + summary.lost

                local bt = bracketTotals[meta.key]
                if not bt then
                    bt = { played = 0, won = 0, lost = 0, mostPlayedChar = nil, mostPlayedGames = 0 }
                    bracketTotals[meta.key] = bt
                end
                bt.played = bt.played + summary.played
                bt.won    = bt.won + summary.won
                bt.lost   = bt.lost + summary.lost
                if summary.played > bt.mostPlayedGames then
                    bt.mostPlayedChar  = charKey
                    bt.mostPlayedGames = summary.played
                end

                if summary.seasonBest > bestRating then
                    bestRating        = summary.seasonBest
                    bestRatingChar    = charKey
                    bestRatingBracket = meta.label
                end

                -- Tally games played per spec/class from the raw match log —
                -- bracket-agnostic and accounts for characters who respecced
                -- mid-season, unlike assuming their current spec covers every
                -- game played.
                local history = charData.mmrHistory and charData.mmrHistory[meta.key]
                if history then
                    for _, m in ipairs(history) do
                        local weight = (m.roundsWon and m.roundsLost) and (m.roundsWon + m.roundsLost) or 1
                        if weight > 0 then
                            if charData.class then
                                classGameCounts[charData.class] = (classGameCounts[charData.class] or 0) + weight
                            end
                            if m.specID and m.specID > 0 then
                                specGameCounts[m.specID] = (specGameCounts[m.specID] or 0) + weight
                            end
                        end
                    end
                end
            end
        end

        if charHadGames then
            if charData.class then
                classRosterCounts[charData.class] = (classRosterCounts[charData.class] or 0) + 1
                classRosterChars[charData.class]  = classRosterChars[charData.class] or {}
                table.insert(classRosterChars[charData.class], charKey)
            end
        end
    end

    -- Class roster breakdown — icon + count per class, sorted by count desc,
    -- e.g. [Warrior icon]x2  [Mage icon]x1 --------------
    local classBreakdownIcons = {}
    do
        local parts = {}
        for classToken, count in pairs(classRosterCounts) do
            table.insert(parts, { token = classToken, count = count })
        end
        table.sort(parts, function(a, b)
            if a.count ~= b.count then return a.count > b.count end
            return a.token < b.token
        end)
        for _, part in ipairs(parts) do
            local label = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[part.token]) or part.token
            table.insert(classBreakdownIcons, {
                icon  = GetSpecOrClassIcon(nil, part.token),
                count = part.count,
                label = label,
                chars = classRosterChars[part.token],
                color = RAID_CLASS_COLORS[part.token],
            })
        end
    end

    -- Most played class / spec by weighted games played ----------------
    local mostPlayedClassStr, mostPlayedClassSub, mostPlayedClassIcon = "—", nil, nil
    do
        local mostPlayedClass, mostPlayedGames = nil, 0
        for classToken, games in pairs(classGameCounts) do
            if games > mostPlayedGames then
                mostPlayedClass, mostPlayedGames = classToken, games
            end
        end
        if mostPlayedClass then
            local label = (LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[mostPlayedClass]) or mostPlayedClass
            mostPlayedClassStr  = label
            mostPlayedClassSub  = "(" .. mostPlayedGames .. " games played)"
            mostPlayedClassIcon = GetSpecOrClassIcon(nil, mostPlayedClass)
        end
    end

    local mostPlayedSpecStr, mostPlayedSpecSub, mostPlayedSpecIcon = "—", nil, nil
    do
        local mostPlayedSpec, mostPlayedGames = nil, 0
        for specID, games in pairs(specGameCounts) do
            if games > mostPlayedGames then
                mostPlayedSpec, mostPlayedGames = specID, games
            end
        end
        if mostPlayedSpec then
            local _si = GetCachedSpecInfo(mostPlayedSpec)
            local label = (_si and _si.name) or "Unknown Spec"
            mostPlayedSpecStr  = label
            mostPlayedSpecSub  = "(" .. mostPlayedGames .. " games played)"
            mostPlayedSpecIcon = GetSpecOrClassIcon(mostPlayedSpec, nil)
        end
    end

    -- Favourite bracket — whichever bracket has the most combined games
    -- played across the whole roster.
    local favoriteBracketStr, favoriteBracketSub, favoriteBracketIcon = "—", nil, nil
    do
        local favoriteGames = 0
        for _, meta in ipairs(BRACKET_META) do
            local bt = bracketTotals[meta.key]
            if bt and bt.played > favoriteGames then
                favoriteGames       = bt.played
                favoriteBracketStr  = meta.label
                favoriteBracketSub  = "(" .. bt.played .. " games played)"
                favoriteBracketIcon = meta.icon
            end
        end
    end

    return {
        totalGames = totalGames, totalWon = totalWon, totalLost = totalLost,
        bracketTotals = bracketTotals,
        bestRating = bestRating, bestRatingChar = bestRatingChar, bestRatingBracket = bestRatingBracket,
        charCount = #charList,
        classBreakdownIcons = classBreakdownIcons,
        mostPlayedClassStr = mostPlayedClassStr, mostPlayedClassSub = mostPlayedClassSub, mostPlayedClassIcon = mostPlayedClassIcon,
        mostPlayedSpecStr  = mostPlayedSpecStr,  mostPlayedSpecSub  = mostPlayedSpecSub,  mostPlayedSpecIcon  = mostPlayedSpecIcon,
        favoriteBracketStr = favoriteBracketStr, favoriteBracketSub = favoriteBracketSub, favoriteBracketIcon = favoriteBracketIcon,
        titleProgress = BuildTitleProgressData(charList),
    }
end

-- ── Totals breakdown popup (Honor/Conquest/Gold) ───────────────────────────
-- Custom interactive replacement for the native GameTooltip these summary
-- totals used to use. A character left behind by a realm transfer can't be
-- reliably auto-detected as "the same character" (UnitGUID is realm-scoped,
-- so it changes on a real transfer — see the GUID rename/transfer migration
-- comment near ADDON_LOADED) and it may already be filtered out of the main
-- roster by "Hide Characters with No Ratings" once its ratings are cleared,
-- leaving no row there to right-click Delete Character on. This popup lists
-- every character contributing to a total with a small delete control right
-- on each row, so a stale entry is always reachable from wherever its stale
-- number is visible.
local _totalsPopup
local _totalsPopupRows = {}
local TP_PAD, TP_ROW_H, TP_WIDTH = 12, 20, 260
local TP_HIDE_DELAY = 0.25   -- seconds off both the popup and its button before it closes

-- Closes the popup once the mouse has been off both it and the button that
-- opened it for a moment. Checked all the time while it's shown: the old
-- check ran once after an OnLeave, and leaving the popup straight from a
-- row's delete button (a child frame) never fired the popup's own OnLeave,
-- so it stayed open until it was hovered again.
local function TotalsPopupOnUpdate(self, elapsed)
    if self:IsMouseOver() or (self.triggerBtn and self.triggerBtn:IsMouseOver()) then
        self.away = 0
        return
    end
    self.away = (self.away or 0) + elapsed
    if self.away >= TP_HIDE_DELAY then self:Hide() end
end

local function EnsureTotalsPopup()
    if _totalsPopup then return _totalsPopup end
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetFrameStrata("TOOLTIP")
    f:SetFrameLevel(800)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:Hide()
    f:SetBackdrop({
        bgFile   = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0.04, 0.04, 0.09, 0.97)
    f:SetBackdropBorderColor(0.36, 0.36, 0.48, 1.0)

    f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    f.title:SetPoint("TOPLEFT", TP_PAD, -10)
    RegisterTrackedFont(f.title, 13, "OUTLINE")

    -- How many characters are listed, on the title's line
    f.count = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.count:SetPoint("TOPRIGHT", -TP_PAD, -12)
    f.count:SetJustifyH("RIGHT")
    f.count:SetTextColor(0.55, 0.55, 0.55, 1)
    RegisterTrackedFont(f.count, 11, "")

    f.emptyText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.emptyText:SetJustifyH("LEFT")
    f.emptyText:SetTextColor(0.6, 0.6, 0.6, 1)
    RegisterTrackedFont(f.emptyText, 11, "")

    f.hint = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    f.hint:SetJustifyH("LEFT")
    f.hint:SetWordWrap(true)
    f.hint:SetTextColor(0.55, 0.55, 0.55, 1)
    RegisterTrackedFont(f.hint, 10, "")

    -- Separates an account-wide entry (e.g. Warband Bank — no char, always
    -- listed first) from the per-character rows below it.
    f.divider = f:CreateTexture(nil, "ARTWORK")
    f.divider:SetHeight(1)
    f.divider:SetColorTexture(0.45, 0.45, 0.5, 0.6)
    f.divider:Hide()

    f:SetScript("OnShow", function(self) self.away = 0 end)
    f:SetScript("OnUpdate", TotalsPopupOnUpdate)
    f:SetScript("OnHide", function(self)
        -- Take a delete button's tooltip with it
        local owner = GameTooltip:GetOwner()
        if owner and owner.isTotalsDelete then GameTooltip:Hide() end
    end)

    _totalsPopup = f
    return f
end

-- A row: name and amount; while it's hovered, a highlight and its delete
-- button. Deleting is for a character left behind (e.g. by a realm
-- transfer) and asks first, so the button only shows on the row you point at.
local function ShowRowHover(row, on)
    row.band:SetShown(on)
    -- 7.0: no delete here; clicking a character opens Manage Characters
    row.deleteBtn:SetShown(on and row.deleteBtn.charKey ~= nil and not PVPHUB.Characters)
end

local function GetTotalsPopupRow(n)
    if _totalsPopupRows[n] then return _totalsPopupRows[n] end
    local f = EnsureTotalsPopup()

    local row = CreateFrame("Frame", nil, f)
    row:SetHeight(TP_ROW_H)
    row:SetWidth(TP_WIDTH)
    row:EnableMouse(true)

    row.band = row:CreateTexture(nil, "BACKGROUND")
    row.band:SetPoint("TOPLEFT", -4, 0)
    row.band:SetPoint("BOTTOMRIGHT", 4, 0)
    row.band:SetColorTexture(1, 1, 1, 0.06)
    row.band:Hide()

    row.deleteBtn = CreateFrame("Button", nil, row)
    row.deleteBtn.isTotalsDelete = true
    row.deleteBtn:SetSize(16, 16)
    row.deleteBtn:SetPoint("RIGHT", row, "RIGHT", 0, 0)
    row.deleteBtn.text = row.deleteBtn:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    row.deleteBtn.text:SetAllPoints()
    row.deleteBtn.text:SetJustifyH("CENTER")
    row.deleteBtn.text:SetText("|cff888888x|r")
    row.deleteBtn:Hide()
    row.deleteBtn:SetScript("OnEnter", function(self)
        self.text:SetText("|cffff4040x|r")
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Remove this character")
        GameTooltip:AddLine("Permanently deletes all PVPHUB data for this character. You'll be asked first.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    row.deleteBtn:SetScript("OnLeave", function(self)
        self.text:SetText("|cff888888x|r")
        GameTooltip:Hide()
        if not row:IsMouseOver() then ShowRowHover(row, false) end
    end)
    row.deleteBtn:SetScript("OnClick", function(self)
        local charKey = self.charKey
        if not charKey then return end
        if _totalsPopup then _totalsPopup:Hide() end
        PVPHUB._deleteCharCtx = charKey
        PVPHUB.Dialogs["PVPHUB_DELETE_CHARACTER"].text =
            "Are you sure you want to permanently delete all data for |cff4da6ff" .. charKey .. "|r?\n\nThis action cannot be undone!"
        PVPHUB.ShowDialog("PVPHUB_DELETE_CHARACTER")
    end)

    -- Moving onto the delete button counts as still on the row
    row:SetScript("OnEnter", function(self) ShowRowHover(self, true) end)
    row:SetScript("OnLeave", function(self)
        if not self:IsMouseOver() then ShowRowHover(self, false) end
    end)
    -- 7.0: a click opens Manage Characters on that character
    row:SetScript("OnMouseUp", function(self)
        local charKey = self.deleteBtn.charKey
        if charKey and PVPHUB.Characters then
            if _totalsPopup then _totalsPopup:Hide() end
            PVPHUB.Characters.Open(charKey)
        end
    end)

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.name:SetPoint("LEFT", row, "LEFT", 0, 0)
    row.name:SetJustifyH("LEFT")
    row.name:SetWidth(170) -- fixed, so a long realm name can't overlap the value/delete button
    row.name:SetWordWrap(false)
    RegisterTrackedFont(row.name, 12, "")

    -- Stays put whether the delete button shows or not
    row.value = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.value:SetPoint("RIGHT", row.deleteBtn, "LEFT", -8, 0)
    row.value:SetJustifyH("RIGHT")
    RegisterTrackedFont(row.value, 12, "")

    _totalsPopupRows[n] = row
    return row
end

-- entries: { { char = charKey, coloredName = "...", value = "..." }, ... },
-- already sorted by the caller.
local function ShowTotalsPopup(triggerBtn, titleText, titleColor, entries)
    local popup = EnsureTotalsPopup()
    popup.triggerBtn = triggerBtn
    popup:ClearAllPoints()
    popup:SetPoint("TOP", triggerBtn, "BOTTOM", 0, -4)

    popup.title:SetText(titleText)
    popup.title:SetTextColor(unpack(titleColor))

    for _, row in ipairs(_totalsPopupRows) do row:Hide() end

    local y = -10 - popup.title:GetStringHeight() - 8
    local chars = 0

    if #entries == 0 then
        popup.emptyText:ClearAllPoints()
        popup.emptyText:SetPoint("TOPLEFT", TP_PAD, y)
        popup.emptyText:SetText("No data")
        popup.emptyText:Show()
        y = y - popup.emptyText:GetStringHeight() - 8
    else
        popup.emptyText:Hide()
        popup.divider:Hide()
        for i, entry in ipairs(entries) do
            local row = GetTotalsPopupRow(i)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", TP_PAD, y)
            row.name:SetText(entry.coloredName)
            row.value:SetText(entry.value)
            -- Entries with no char (e.g. Warband Bank — account-wide, not a
            -- character) get no delete button; there's nothing to delete.
            row.deleteBtn.charKey = entry.char
            ShowRowHover(row, false)
            row:Show()
            y = y - TP_ROW_H
            if entry.char then chars = chars + 1 end

            -- Visually separate an account-wide entry from the character
            -- rows below it with a divider line and a little extra room.
            if entry.char == nil and entries[i + 1] then
                popup.divider:ClearAllPoints()
                popup.divider:SetPoint("TOPLEFT",  TP_PAD,  y - 3)
                popup.divider:SetPoint("TOPRIGHT", -TP_PAD, y - 3)
                popup.divider:Show()
                y = y - 7
            end
        end
    end
    popup.count:SetText(chars > 0 and (chars .. (chars == 1 and " character" or " characters")) or "")

    popup.hint:ClearAllPoints()
    popup.hint:SetPoint("TOPLEFT", TP_PAD, y - 4)
    popup.hint:SetWidth(TP_WIDTH)
    if PVPHUB.Characters then
        popup.hint:SetText(chars > 0 and "Click a character to manage it (merge after a server transfer, hide, delete)." or "")
    else
        popup.hint:SetText(chars > 0 and "Hover a character to remove it with |cffff5555x|r, e.g. one left behind by a realm transfer." or "")
    end
    y = y - 4 - (chars > 0 and popup.hint:GetStringHeight() or 0)

    popup:SetWidth(TP_WIDTH + TP_PAD * 2)
    popup:SetHeight(-y + 12)
    popup:Show()
end

local _pvpTip     = nil   -- Frame, created lazily
local _pvpTipPool = {}    -- pooled rows: [n] = { icon, c1, c2, c3, c4 }
local _pvpTipUsed = 0     -- rows consumed this render
local _pvpTipY    = 0     -- current Y cursor (pixels from frame top)
local _pvpTipSeps = {}    -- pooled separator textures (kept for compat, no longer used)
local _pvpTipSepN = 0
local _pvpTipBands = {}   -- pooled background band quads (BORDER layer)
local _pvpTipBandN = 0

-- Layout constants
local PT_W   = 350   -- total frame width
local PT_PAD = 10    -- horizontal padding
local PT_ROW = 21    -- body row height (spec rows)
local PT_SPC = 5     -- generic spacer height
local PT_TTL = 22    -- title row height
local PT_SUB = 16    -- subtitle row height

-- Spec rows   [icon | name | CR | MMR ]  (values are number-only, color = gold/blue)
local SP_NAME = PT_PAD + 22   -- 32
local SP_CR   = 128
local SP_MMR  = 184

-- Match-history columns  [icon | mmr | w/l | date ]
-- MH_SIDE adds symmetric left/right breathing room so rows don't span the full frame width.
local MH_SIDE = 10             -- extra inset on each side for match-history rows
local MH_COL1 = PT_PAD + MH_SIDE + 22   -- 42  (text start after icon)
local MH_COL2 = 155 + MH_SIDE           -- 165 W/L column start
local MH_COL3 = 230 + MH_SIDE           -- 240 Date column start


local function EnsurePvPTip()
    if _pvpTip then return _pvpTip end
    local f = CreateFrame("Frame", "PVPHUBRatingTooltip", UIParent, "BackdropTemplate")
    f:SetWidth(PT_W)
    f:SetHeight(60)
    f:SetFrameStrata("TOOLTIP")
    f:SetFrameLevel(800)
    f:SetClampedToScreen(true)
    f:Hide()
    f:SetBackdrop({
        bgFile   = "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = 16,
        insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f:SetBackdropColor(0.04, 0.04, 0.09, 0.97)
    f:SetBackdropBorderColor(0.36, 0.36, 0.48, 1.0)
    _pvpTip = f
    return f
end

local function GetPvPTipRow(n)
    if _pvpTipPool[n] then return _pvpTipPool[n] end
    local f = EnsurePvPTip()

    local icon = f:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetTexCoord(0.0625, 0.9375, 0.0625, 0.9375)
    icon:Hide()

    local function MakeFS()
        local fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        RegisterTrackedFont(fs, 12, "")
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(false)
        fs:Hide()
        return fs
    end

    local row = { icon = icon, c1 = MakeFS(), c2 = MakeFS(), c3 = MakeFS(), c4 = MakeFS() }
    _pvpTipPool[n] = row
    return row
end

local function HidePvPTipRowsFrom(n)
    for i = n, #_pvpTipPool do
        local r = _pvpTipPool[i]
        r.icon:Hide()
        r.c1:Hide(); r.c2:Hide(); r.c3:Hide(); r.c4:Hide()
    end
end

-- Draw a full-width row-highlight band that fades in from the left and out to the right.
-- Each call uses two pooled textures (left gradient + right gradient).
local function PvPTipBand(h, r, g, b, a)
    local f = EnsurePvPTip()
    _pvpTipBandN = _pvpTipBandN + 1
    local pair = _pvpTipBands[_pvpTipBandN]
    if not pair then
        local tL = f:CreateTexture(nil, "BORDER")
        tL:SetTexture("Interface\\Buttons\\WHITE8x8")
        local tR = f:CreateTexture(nil, "BORDER")
        tR:SetTexture("Interface\\Buttons\\WHITE8x8")
        pair = { left = tL, right = tR }
        _pvpTipBands[_pvpTipBandN] = pair
    end
    local cFull = CreateColor(r or 1, g or 1, b or 1, a or 0.20)
    local cNone = CreateColor(r or 1, g or 1, b or 1, 0)
    -- 1px inset top+bottom so adjacent rows have a visible gap between bands
    local yTop = _pvpTipY + 1
    local bH   = h - 2
    -- Left half: transparent → solid
    pair.left:SetGradient("HORIZONTAL", cNone, cFull)
    pair.left:ClearAllPoints()
    pair.left:SetPoint("TOPLEFT",  f, "TOPLEFT",  0, -yTop)
    pair.left:SetPoint("TOPRIGHT", f, "TOP",      0, -yTop)
    pair.left:SetHeight(bH)
    pair.left:Show()
    -- Right half: solid → transparent
    pair.right:SetGradient("HORIZONTAL", cFull, cNone)
    pair.right:ClearAllPoints()
    pair.right:SetPoint("TOPLEFT",  f, "TOP",      0, -yTop)
    pair.right:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -yTop)
    pair.right:SetHeight(bH)
    pair.right:Show()
end

-- Section gap: plain vertical spacing between sections (no visual band).
local function PvPTipSeparator()
    _pvpTipY = _pvpTipY + 6
end

-- Draw a 1px underline at the current Y position with gradient fade on both ends,
-- then advance 3px. Uses two textures per line: left half fades transparent→solid,
-- right half fades solid→transparent. Pooled as pairs in _pvpTipSeps.
local function PvPTipUnderline(r, g, b, a)
    local f  = EnsurePvPTip()
    r, g, b, a = r or 0.8, g or 0.7, b or 0.1, a or 0.6
    _pvpTipSepN = _pvpTipSepN + 1
    local pair = _pvpTipSeps[_pvpTipSepN]
    if not pair then
        pair = {
            left  = f:CreateTexture(nil, "BORDER"),
            right = f:CreateTexture(nil, "BORDER"),
        }
        pair.left:SetTexture("Interface\\Buttons\\WHITE8x8")
        pair.right:SetTexture("Interface\\Buttons\\WHITE8x8")
        _pvpTipSeps[_pvpTipSepN] = pair
    end
    local cNone = CreateColor(r, g, b, 0)
    local cFull = CreateColor(r, g, b, a)
    pair.left:SetGradient("HORIZONTAL", cNone, cFull)
    pair.right:SetGradient("HORIZONTAL", cFull, cNone)
    pair.left:ClearAllPoints()
    pair.right:ClearAllPoints()
    pair.left:SetPoint("TOPLEFT",  f, "TOPLEFT",  PT_PAD, -_pvpTipY)
    pair.left:SetPoint("TOPRIGHT", f, "TOP",       0,     -_pvpTipY)
    pair.right:SetPoint("TOPLEFT",  f, "TOP",       0,     -_pvpTipY)
    pair.right:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PT_PAD, -_pvpTipY)
    pair.left:SetHeight(1)
    pair.right:SetHeight(1)
    pair.left:Show()
    pair.right:Show()
    _pvpTipY = _pvpTipY + 3
end

-- Add one row.
-- iconPath : raw texture path or nil/""
-- c1..c4   : colored text strings ("" or nil = hidden)
-- c1X..c4X : left-edge X of each column (defaults to SP_ values)
-- rowH     : row height (default PT_ROW)
-- large    : c1 uses GameFontNormalLarge instead of GameFontNormal
-- c4, c4X  : optional 4th text column
-- iconX    : optional override for icon left-edge X (default PT_PAD)
local function PvPTipRow(iconPath, c1, c2, c3, c1X, c2X, c3X, rowH, large, c4, c4X, iconX)
    local f = EnsurePvPTip()
    rowH = rowH or PT_ROW
    c1X  = c1X  or SP_NAME
    c2X  = c2X  or SP_CR
    c3X  = c3X  or SP_MMR
    c4X  = c4X  or (PT_W - PT_PAD)
    _pvpTipUsed = _pvpTipUsed + 1
    local row = GetPvPTipRow(_pvpTipUsed)

    if iconPath and iconPath ~= "" then
        row.icon:SetTexture(iconPath)
        row.icon:ClearAllPoints()
        row.icon:SetPoint("TOPLEFT", f, "TOPLEFT", iconX or PT_PAD, -_pvpTipY - 1)
        row.icon:Show()
    else
        row.icon:Hide()
    end

    local function PlaceFS(fs, text, x, maxW, isBig)
        if text and text ~= "" then
            fs:SetFontObject(isBig and "GameFontNormalLarge" or "GameFontNormal")
            fs:SetJustifyH("LEFT")
            fs:ClearAllPoints()
            -- Vertically centre the text within the row height.
            -- GameFontNormal is ~14px; GameFontNormalLarge is ~18px.
            local fontH = isBig and 18 or 14
            local yOff  = math.floor((rowH - fontH) / 2)
            fs:SetPoint("TOPLEFT", f, "TOPLEFT", x, -_pvpTipY - yOff)
            fs:SetWidth(maxW)
            fs:SetText(text)
            fs:Show()
        else
            fs:Hide()
        end
    end
    PlaceFS(row.c1, c1, c1X, c2X - c1X - 4, large)
    PlaceFS(row.c2, c2, c2X, c3X - c2X - 4, false)
    if c4 and c4 ~= "" then
        PlaceFS(row.c3, c3, c3X, c4X - c3X - 4,       false)
        PlaceFS(row.c4, c4, c4X, PT_W - c4X - PT_PAD, false)
    else
        PlaceFS(row.c3, c3, c3X, PT_W - c3X - PT_PAD, false)
        row.c4:Hide()
    end

    _pvpTipY = _pvpTipY + rowH
end

local function PvPTipSpacer(h)
    _pvpTipY = _pvpTipY + (h or PT_SPC)
end

local function PvPTipShow(anchor)
    local f = EnsurePvPTip()
    HidePvPTipRowsFrom(_pvpTipUsed + 1)
    for i = _pvpTipSepN + 1, #_pvpTipSeps do
        if _pvpTipSeps[i] then
            _pvpTipSeps[i].left:Hide()
            _pvpTipSeps[i].right:Hide()
        end
    end
    for i = _pvpTipBandN + 1, #_pvpTipBands do
        if _pvpTipBands[i] then
            _pvpTipBands[i].left:Hide()
            _pvpTipBands[i].right:Hide()
        end
    end
    f:SetHeight(_pvpTipY + PT_PAD)
    f:ClearAllPoints()
    if anchor then
        local aRight  = anchor:GetRight() or 0
        local screenW = GetScreenWidth() / (f:GetEffectiveScale() or 1)
        if aRight + PT_W < screenW then
            f:SetPoint("TOPLEFT",  anchor, "TOPRIGHT",  4, 0)
        else
            f:SetPoint("TOPRIGHT", anchor, "TOPLEFT",  -4, 0)
        end
    else
        local scale = f:GetEffectiveScale() or 1
        local cx, cy = GetCursorPosition()
        cx, cy = cx / scale, cy / scale
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", cx + 14, cy - 14)
    end
    f:Show()
end

local function ResetPvPTip()
    _pvpTipUsed      = 0
    _pvpTipSepN      = 0
    _pvpTipBandN     = 0
    _pvpTipY         = PT_PAD
end

local function ClosePVPHUBRatingTooltip()
    if _pvpTip then _pvpTip:Hide() end
end

-- ── Main builder: replaces the GameTooltip pattern at every call site ──────
local function ShowPVPHUBRatingTooltip(anchor, charKey, bracketKey, ratingsData)
    if not PVPHUB_DB or not PVPHUB_DB[charKey] then return end
    ResetPvPTip()

    local data          = PVPHUB_DB[charKey]
    local isArena       = (bracketKey == "rating2v2" or bracketKey == "rating3v3")
    local currentSpecID = data.specID or data.lastActiveSpecID

    local BRACKET_LABELS = {
        ratingShuffle = "Solo Shuffle",
        ratingBlitz   = "Blitz BG",
        ratingRBG     = "Rated BG",
        rating2v2     = "2v2 Arena",
        rating3v3     = "3v3 Arena",
    }
    local bracketLabel = BRACKET_LABELS[bracketKey] or bracketKey

    -- Title: class-coloured char name
    local charName   = charKey:match("([^-]+)") or charKey
    local classColor = RAID_CLASS_COLORS[data.class or "WARRIOR"] or NORMAL_FONT_COLOR
    local titleText  = string.format("|cff%02x%02x%02x%s|r",
        math.floor(classColor.r * 255),
        math.floor(classColor.g * 255),
        math.floor(classColor.b * 255),
        charName)
    PvPTipRow(nil, titleText, nil, nil, PT_PAD, PT_W - PT_PAD, PT_W - PT_PAD, PT_TTL, true)
    PvPTipRow(nil, "|cff888888" .. bracketLabel .. "|r", nil, nil, PT_PAD, PT_W - PT_PAD, PT_W - PT_PAD, PT_SUB)

    local hasAnyData = false

    -- 7.0: the ladder rank(s), as Blizzard's PvP window shows them
    -- (modules/pvp_tracking.lua)
    for _, rankLine in ipairs(PVPHUB.LadderRankLines and PVPHUB.LadderRankLines(charKey, bracketKey) or {}) do
        hasAnyData = true
        PvPTipRow(rankLine.icon, rankLine.text, nil, nil, rankLine.icon and SP_NAME or PT_PAD, PT_W - PT_PAD, PT_W - PT_PAD)
    end

    -- ── Season title progress (Legend / Strategist / Gladiator) ────────────
    -- Placed right under the bracket label, with the title's own icon, so
    -- it reads as a headline stat rather than something buried near the
    -- bottom. Win count only, e.g. "Gladiator: 6/50" — the requirement text
    -- only lives on the Season tab's title tiles (see AddTitleProgressTiles).
    local titleMeta = TITLE_META_BY_BRACKET[bracketKey]
    if titleMeta then
        local tp = data.titleProgress and data.titleProgress[titleMeta.key]
        if tp and tp.required and tp.required > 0 then
            hasAnyData = true
            local line
            if tp.completed then
                line = "|cfffff700" .. titleMeta.name .. ":|r |cff40ff40Earned!|r"
            else
                local pct      = tp.current / tp.required
                local numColor = pct >= 0.75 and "|cff40ff40" or (pct >= 0.50 and "|cffffd700" or (pct >= 0.25 and "|cffffa500" or "|cffff4040"))
                line = "|cfffff700" .. titleMeta.name .. ":|r " .. numColor .. tp.current .. "/" .. tp.required .. "|r"
            end
            PvPTipRow(tp.icon or titleMeta.icon, line, nil, nil, SP_NAME, PT_W - PT_PAD, PT_W - PT_PAD)
        end
    end

    PvPTipSeparator()
    PvPTipSpacer(2)
    -- Arena W/L is a single bracket-wide stat; Shuffle/Blitz resolves per-spec below.
    local wins, losses, winrate = 0, 0, 0
    if isArena then
        wins, losses, winrate = GetWinLossStats(charKey, bracketKey)
    end

    if bracketKey == "ratingShuffle" or bracketKey == "ratingBlitz" then
        -- 4-column layout: name | CR | MMR | W/L
        local SH_NAME = SP_NAME
        local SH_CR   = 128
        local SH_MMR  = 184
        local SH_WL   = 240
        PvPTipRow(nil, nil, "|cffffd700CR|r", "|cffffd700MMR|r", SH_NAME, SH_CR, SH_MMR, 14, false, "|cffffd700W/L|r", SH_WL)
        PvPTipUnderline()

        local allSpecMMRs = {}
        if data.mmrHistory and data.mmrHistory[bracketKey] then
            for i = #data.mmrHistory[bracketKey], 1, -1 do
                local m = data.mmrHistory[bracketKey][i]
                if m.specID and m.postMatchMMR and m.postMatchMMR > 0 and not allSpecMMRs[m.specID] then
                    allSpecMMRs[m.specID] = m.postMatchMMR
                end
            end
        end

        -- Also surface specs that have a stored rating but no recorded match history.
        if type(ratingsData) == "table" then
            for specID, rating in pairs(ratingsData) do
                if rating > 0 and not allSpecMMRs[specID] then
                    local lkm = data.lastKnownMMR
                                and data.lastKnownMMR[bracketKey]
                                and data.lastKnownMMR[bracketKey][specID]
                    allSpecMMRs[specID] = (lkm and lkm.mmr and lkm.mmr > 0) and lkm.mmr or 0
                end
            end
        end


        if next(allSpecMMRs) then
            hasAnyData = true
            local specList = {}
            for specID, mmr in pairs(allSpecMMRs) do
                table.insert(specList, { specID = tonumber(specID), mmr = mmr })
            end

            -- Add current spec if unrated (rating=0) and not already listed.
            if currentSpecID and not allSpecMMRs[currentSpecID] then
                if type(ratingsData) == "table" and ratingsData[currentSpecID] ~= nil then
                    table.insert(specList, { specID = currentSpecID, mmr = 0 })
                end
            end

            -- Active spec first; then MMR desc; then CR desc as tiebreak.
            table.sort(specList, function(a, b)
                local aActive = (a.specID == currentSpecID)
                local bActive = (b.specID == currentSpecID)
                if aActive ~= bActive then return aActive end
                if a.mmr ~= b.mmr then return a.mmr > b.mmr end
                local aRating = type(ratingsData) == "table" and (ratingsData[a.specID] or 0) or 0
                local bRating = type(ratingsData) == "table" and (ratingsData[b.specID] or 0) or 0
                return aRating > bRating
            end)

            for _, spec in ipairs(specList) do
                local specName, iconPath = "Unknown", nil
                if spec.specID and spec.specID > 0 then
                    local _si = GetCachedSpecInfo(spec.specID)
                    specName = (_si and _si.name) or specName
                    iconPath = _si and _si.icon
                end
                local specRating = 0
                if type(ratingsData) == "number" then
                    specRating = ratingsData
                elseif type(ratingsData) == "table" and spec.specID then
                    specRating = ratingsData[spec.specID] or 0
                end
                local active = (spec.specID == currentSpecID)
                local nameC  = active and "|cff40ff40" or "|cff777777"
                local crC    = active and "|cffffd700" or "|cff777777"
                local mmrC   = active and "|cff4da6ff" or "|cff555555"
                local crTxt  = specRating > 0 and (crC .. specRating .. "|r")
                               or (active and "|cffffd7000|r" or "")
                local mmrTxt = spec.mmr > 0 and (mmrC .. spec.mmr .. "|r") or ""
                local sw, sl, swr = GetWinLossStats(charKey, bracketKey, spec.specID)
                local wlTxt = ""
                if sw + sl > 0 then
                    local pctCol = swr >= 60 and "|cff40ff40" or (swr >= 55 and "|cffffa500" or "|cffff4040")
                    local cntC   = active and "|cffcccccc" or "|cff555555"
                    local dimPct = active and pctCol or "|cff555555"
                    wlTxt = cntC .. sw .. "-" .. sl .. "|r " .. dimPct .. string.format("(%.1f%%)", swr) .. "|r"
                end
                PvPTipRow(iconPath, nameC .. specName .. "|r", crTxt, mmrTxt,
                          SH_NAME, SH_CR, SH_MMR, nil, false, wlTxt, SH_WL)
            end
        end
    else
        -- Arena brackets (3-column layout: name | CR | MMR)
        PvPTipRow(nil, nil, "|cffffd700CR|r", "|cffffd700MMR|r", SP_NAME, SP_CR, SP_MMR, 14)
        PvPTipUnderline()
        local allSpecMMRs = {}
        if data.mmrHistory and data.mmrHistory[bracketKey] then
            for i = #data.mmrHistory[bracketKey], 1, -1 do
                local m = data.mmrHistory[bracketKey][i]
                if m.specID and m.postMatchMMR and m.postMatchMMR > 0 and not allSpecMMRs[m.specID] then
                    allSpecMMRs[m.specID] = { mmr = m.postMatchMMR }
                end
            end
        end
        if not next(allSpecMMRs) then
            allSpecMMRs = GetAllSpecMMRs(charKey, bracketKey)
        end
        local mmrData = data.mmrData and data.mmrData[bracketKey]
        if mmrData and mmrData.mmr and mmrData.mmr > 0 then
            local cID = mmrData.specID or data.specID or data.lastActiveSpecID
            if cID and not allSpecMMRs[cID] then
                allSpecMMRs[cID] = { mmr = mmrData.mmr }
            end
        end

        if next(allSpecMMRs) then
            hasAnyData = true
            local specList = {}
            for specID, d in pairs(allSpecMMRs) do
                table.insert(specList, { specID = tonumber(specID), mmr = type(d) == "table" and d.mmr or d })
            end
            table.sort(specList, function(a, b) return a.mmr > b.mmr end)

            for _, spec in ipairs(specList) do
                local specName, iconPath = "Unknown", nil
                if spec.specID and spec.specID > 0 then
                    local _si = GetCachedSpecInfo(spec.specID)
                    specName = (_si and _si.name) or specName
                    iconPath = _si and _si.icon
                end
                local specRating = 0
                if type(ratingsData) == "number" then specRating = ratingsData
                elseif type(ratingsData) == "table" and spec.specID then
                    specRating = ratingsData[spec.specID] or 0
                end
                local active = (spec.specID == currentSpecID)
                local nameC  = active and "|cff40ff40" or "|cff777777"
                local crC    = active and "|cffffd700" or "|cff777777"
                local mmrC   = active and "|cff4da6ff" or "|cff555555"
                local crTxt  = specRating > 0 and (crC .. specRating .. "|r")
                               or (active and "|cffffd7000|r" or "")
                local mmrTxt = spec.mmr > 0 and (mmrC .. spec.mmr .. "|r") or ""
                PvPTipRow(iconPath, nameC .. specName .. "|r", crTxt, mmrTxt)
            end
        elseif mmrData and mmrData.mmr and mmrData.mmr > 0 then
            hasAnyData = true
            PvPTipRow(nil, "|cffccccccMMR|r", "|cff4da6ff" .. mmrData.mmr .. "|r", nil)
        end
    end

    -- ── Win / Loss (Arena only — Shuffle/Blitz shows it per-spec in the W/L column) ──
    if isArena and wins + losses > 0 then
        local wrC   = winrate >= 60 and "|cff40ff40" or (winrate >= 55 and "|cffffa500" or "|cffff4040")
        local wlLine = "|cffcccccc" .. wins .. "-" .. losses .. "|r "
                       .. wrC .. string.format("(%.1f%%)|r", winrate)
        PvPTipSpacer(3)
        PvPTipRow("Interface\\Icons\\Achievement_Arena_2v2_7", wlLine, nil, nil,
                  SP_NAME, PT_W - PT_PAD, PT_W - PT_PAD)
    end

    -- ── Match history ───────────────────────────────────────────────────────
    if data.mmrHistory and data.mmrHistory[bracketKey] then
        local history  = data.mmrHistory[bracketKey]
        local numShow  = PVPHUB_SETTINGS.matchHistoryEntries or 1
        local matches  = {}
        for i = math.max(1, #history - numShow + 1), #history do
            table.insert(matches, history[i])
        end

        if #matches > 0 then
            hasAnyData = true
            PvPTipSeparator()
            PvPTipSpacer(4)

            -- Column header (unified: MMR | W/L | Date)
            PvPTipRow(nil,
                "|cffffd700MMR|r", "|cffffd700W/L|r", "|cffffd700Date|r",
                MH_COL1, MH_COL2, MH_COL3)
            PvPTipUnderline()

            for i = #matches, 1, -1 do
                local match = matches[i]
                local iPath = nil
                if match.specID and match.specID > 0 then
                    local _si = GetCachedSpecInfo(match.specID)
                    iPath = _si and _si.icon
                end
                local tText   = match.timestamp and FormatTimestamp(match.timestamp) or ""
                local dateCol = tText ~= "" and ("|cff666666" .. tText .. "|r") or ""

                -- Row highlight with edge fade: green=win, red=loss, grey=draw
                local rowWin, rowLoss, rowDraw = false, false, false
                if not isArena then
                    if match.roundsWon ~= nil and match.roundsLost ~= nil then
                        rowWin  = match.roundsWon  > match.roundsLost
                        rowLoss = match.roundsWon  < match.roundsLost
                        rowDraw = match.roundsWon == match.roundsLost
                    elseif match.ratingChange ~= nil then
                        rowWin  = match.ratingChange > 0
                        rowLoss = match.ratingChange < 0
                    end
                else
                    if match.ratingChange ~= nil then
                        rowWin  = match.ratingChange > 0
                        rowLoss = match.ratingChange < 0
                        -- Floor-protection: ratingChange==0 but the player still lost.
                        -- Use the stored winner/playerFaction to determine the true result.
                        if not rowWin and not rowLoss and match.winner ~= nil and match.playerFaction ~= nil then
                            if match.winner == match.playerFaction then
                                rowWin  = true
                            else
                                rowLoss = true
                            end
                        end
                    end
                end
                if rowWin  then PvPTipBand(PT_ROW, 0.0,  0.55, 0.10, 0.30) end
                if rowLoss then PvPTipBand(PT_ROW, 0.55, 0.04, 0.04, 0.30) end
                if rowDraw then PvPTipBand(PT_ROW, 0.45, 0.45, 0.45, 0.22) end

                if isArena then
                    local mmrAbs    = (match.postMatchMMR and match.postMatchMMR > 0) and ("|cffffffff" .. match.postMatchMMR .. "|r") or "|cff666666?|r"
                    local crCh      = match.ratingChange or 0
                    -- Determine W/L label.  Primary source: ratingChange sign.
                    -- Fallback for ratingChange==0 (floor-protection loss): use winner vs playerFaction.
                    local wlTxt
                    if crCh > 0 then
                        wlTxt = "|cff40ff40W|r"
                    elseif crCh < 0 then
                        wlTxt = "|cffff4040L|r"
                    elseif match.winner ~= nil and match.playerFaction ~= nil then
                        if match.winner == match.playerFaction then
                            wlTxt = "|cff40ff40W|r"
                        else
                            wlTxt = "|cffff4040L|r"
                        end
                    else
                        wlTxt = "|cffaaaaaa-|r"
                    end
                    local dateWhite = tText ~= "" and ("|cffffffff" .. tText .. "|r") or ""
                    PvPTipRow(iPath, mmrAbs, wlTxt, dateWhite, MH_COL1, MH_COL2, MH_COL3, nil, nil, nil, nil, PT_PAD + MH_SIDE)
                else
                    local mCh       = match.mmrChange or 0
                    local mC        = mCh >= 0 and "|cff40ff40" or "|cffff4040"
                    local mS        = mCh >= 0 and "+" or ""
                    local mmrAbs    = (match.postMatchMMR and match.postMatchMMR > 0) and ("|cffffffff" .. match.postMatchMMR .. "|r ") or ""
                    local wlTxt     = ""
                    if match.roundsWon ~= nil and match.roundsLost ~= nil then
                        local rc = match.roundsWon > match.roundsLost and "|cff40ff40"
                                   or (match.roundsWon < match.roundsLost and "|cffff4040" or "|cffaaaaaa")
                        wlTxt = rc .. match.roundsWon .. "-" .. match.roundsLost .. "|r"
                    end
                    local dateWhite = tText ~= "" and ("|cffffffff" .. tText .. "|r") or ""
                    PvPTipRow(iPath,
                        mmrAbs .. mC .. "(" .. mS .. mCh .. ")|r",
                        wlTxt,
                        dateWhite,
                        MH_COL1, MH_COL2, MH_COL3, nil, nil, nil, nil, PT_PAD + MH_SIDE)
                end
            end
        end
    end

    if not hasAnyData then
        PvPTipSpacer(6)
        PvPTipRow(nil, "|cffccccccNo data available|r", nil, "|cff888888Play to track|r",
                  PT_PAD, SP_NAME, SP_MMR)
    end

    PvPTipSpacer(PT_PAD)
    PvPTipShow(anchor)
end

-- Exposed for queue_timer.lua: show the full match-history tooltip for a
-- rated bracket by its short display name ("Shuffle", "2v2", etc.).
local QUEUE_BRACKET_KEY_MAP = {
    ["Shuffle"]  = "ratingShuffle",
    ["Blitz BG"] = "ratingBlitz",
    ["Rated BG"] = "ratingRBG",
    ["2v2"]      = "rating2v2",
    ["3v3"]      = "rating3v3",
}
-- The card view's bracket tiles open the same tooltip (modules/cards.lua)
PVPHUB._ShowRatingTooltip  = ShowPVPHUBRatingTooltip
PVPHUB._CloseRatingTooltip = ClosePVPHUBRatingTooltip

function PVPHUB:ShowQueueBracketTooltip(anchor, displayName)
    local bracketKey = QUEUE_BRACKET_KEY_MAP[displayName]
    if not bracketKey then return end
    local charKey = GetFullName()
    if not charKey or charKey == "" or charKey == "-" then return end
    if not PVPHUB_DB or not PVPHUB_DB[charKey] then return end
    ShowPVPHUBRatingTooltip(anchor, charKey, bracketKey, PVPHUB_DB[charKey][bracketKey])
end

-- Ask the server to push fresh rated stats; PVP_RATED_STATS_UPDATE fires when
-- it responds.
--
-- This wrapper used to call C_PvP.RequestBracketStats / C_PvP.RequestSeasonBestInfo.
-- Neither exists (verified against the 12.1 UI source and the generated API
-- documentation), and both were behind `if X then` guards — so this function
-- silently did nothing, while shadowing the REAL global of the same name for
-- every caller in this file. Ratings still refreshed only because
-- modules/pvp_tracking.lua independently calls the genuine global.
--
-- Resolved through _G at call time rather than captured at load time: the
-- lookup can't accidentally bind to this wrapper (a `local function` shadows
-- the global only for this chunk, not in _G), and it stays correct no matter
-- when the global becomes available. The identity check is belt-and-braces
-- against infinite recursion if anything ever assigns this into _G.
local function RequestRatedInfo()
    local fn = _G.RequestRatedInfo
    if type(fn) == "function" and fn ~= RequestRatedInfo then
        fn()
    end
end

local function UpdatePvPRatings()
    local charKey = GetFullName()
    if not charKey or charKey == "" or charKey == "-" then 
        DebugPrint("Invalid character name, skipping PvP update")
        return 
    end
    
    -- Ensure database integrity
    if not ValidateAndRestoreData() then
        DebugPrint("Database validation failed during PvP update")
    end
    
    PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}

    for _, bracket in ipairs(PVP_BRACKETS) do
        local rating = 0
        
        -- Try different API calls for different brackets
        if bracket.key == "ratingShuffle" then
            -- This used to try two "methods", the second of which called the
            -- non-existent C_PvP.RequestBracketStats before retrying. With that
            -- removed the two were identical, so a single guarded read is all
            -- that ever did any work. Fresh data is requested via
            -- RequestRatedInfo() on the events that need it.
            local success, result = pcall(GetPersonalRatedInfo, 7)
            if success and result and result > 0 then
                rating = result
            end
        elseif bracket.key == "ratingBlitz" then
            -- Same as the Shuffle branch above: the second "method" called the
            -- non-existent C_PvP.RequestBracketStats and the third read
            -- PVPRatedFrame.seasonBest, a frame field that does not exist in
            -- 12.1 either. Only the plain read ever produced a value.
            local success, result = pcall(GetPersonalRatedInfo, 9)
            if success and result and result > 0 then
                rating = result
            end
        else
            -- Regular 2v2/3v3 brackets
            local success, result = pcall(GetPersonalRatedInfo, bracket.id)
            if success and result then
                rating = result
            end
        end
        
        rating = rating or 0

        -- Special handling for Solo Shuffle and Blitz to store per-spec
        if bracket.key == "ratingShuffle" or bracket.key == "ratingBlitz" then
            -- Always query the live spec from the API to avoid a race condition where
            -- PLAYER_SPECIALIZATION_CHANGED fires mid-transition and the DB specID still
            -- points to the OLD spec, causing a 0-rating to overwrite the old spec's entry.
            local currentSpecID = nil
            local specIndex = GetSpecIndex()
            if specIndex then
                local ok, sid = pcall(GetSpecInfo, specIndex)
                if ok and sid and sid > 0 then
                    currentSpecID = sid
                    -- Keep DB in sync while we're here
                    PVPHUB_DB[charKey].specID = sid
                    PVPHUB_DB[charKey].lastActiveSpecID = sid
                end
            end
            -- Fallback to stored value only if the live query failed
            if not currentSpecID then
                currentSpecID = PVPHUB_DB[charKey].specID
            end

            -- Always initialize as table if it doesn't exist or is a number
            if type(PVPHUB_DB[charKey][bracket.key]) ~= "table" then
                PVPHUB_DB[charKey][bracket.key] = {}
            end
            
            -- Store rating for current spec — guard against specID=0 (truthy in Lua but
            -- means "no spec", would create a ghost [0] key causing false multi-spec stars).
            -- Also skip if this fires within 1.5s of a spec change: PVP_RATED_STATS_UPDATE
            -- can arrive immediately with the OLD spec's data still in the client cache,
            -- which would write the stale rating into the new spec's slot.  The 3.5s
            -- fallback timer always runs past this window with a guaranteed-fresh cache.
            -- Only write per-spec rating when _pvpCacheReady is true, meaning
            -- PVP_RATED_STATS_UPDATE has fired and confirmed the cache is fresh
            -- for this character session.  This prevents cross-character cache
            -- contamination (e.g. previous character's rating bleeding in) AND
            -- spec-change stale writes (first PVP_RATED_STATS_UPDATE after spec
            -- switch still has old-spec data; _pvpCacheReady isn't set until the
            -- second fire, which has the correct new-spec data).
            if currentSpecID and currentSpecID > 0 and PVPHUB._pvpCacheReady then
                -- Usually a no-op (pvp_tracking.lua wrote the new value first),
                -- but catches a change if this path got there first.
                PVPHUB.NoteRatingChange(charKey, bracket.key, currentSpecID,
                    PVPHUB_DB[charKey][bracket.key][currentSpecID], rating)
                PVPHUB_DB[charKey][bracket.key][currentSpecID] = rating
            end
        else
            -- Regular brackets (2v2, 3v3) store single rating — same guard:
            -- only write after PVP_RATED_STATS_UPDATE confirms server-fresh data.
            if PVPHUB._pvpCacheReady then
                PVPHUB.NoteRatingChange(charKey, bracket.key, nil, PVPHUB_DB[charKey][bracket.key], rating)
                PVPHUB_DB[charKey][bracket.key] = rating
            end
        end
        
        -- Sync wlData from bracketStats (the authoritative source written by
        -- pvp_tracking.lua).  We only do this when _pvpCacheReady is true so we
        -- never overwrite good saved data with stale/pre-match stats.
        -- Including the season number lets GetWinLossStats detect cross-season
        -- stale data for alt characters on future sessions.
        PVPHUB_DB[charKey].wlData = PVPHUB_DB[charKey].wlData or {}
        if PVPHUB._pvpCacheReady then
            local bs = PVPHUB_DB[charKey].bracketStats
                       and PVPHUB_DB[charKey].bracketStats[bracket.key]
            if bs then
                local w     = bs.won   or 0
                local l     = bs.lost  or 0
                local total = w + l
                PVPHUB_DB[charKey].wlData[bracket.key] = {
                    wins    = w,
                    losses  = l,
                    winrate = total > 0 and (w / total * 100) or 0,
                    season  = bs.season,  -- carry season for cross-season validation
                }
            end
        end
    end

    -- Silently track that we've updated this session (no chat noise)
    if not PVPHUB.lastRatingUpdate or PVPHUB.lastRatingUpdate ~= charKey then
        DebugPrint("PvP ratings updated for " .. charKey)
        PVPHUB.lastRatingUpdate = charKey
    end

    -- Refresh whichever windows are visible (coalesced, skipped if unchanged)
    PVPHUB_RefreshUI()
end

-- Warband Bank gold is account-wide (shared across every character on the
-- account), not per-character like GetMoney() — so unlike data.gold it's
-- stored once in PVPHUB_SETTINGS rather than per charKey in PVPHUB_DB, and
-- added to the Total Gold summary once rather than per character. Guarded
-- against the API not existing (older client, or a future rename) since
-- this hasn't been verified against a live game session.
local function FetchWarbandGold()
    if not C_Bank or not C_Bank.FetchDepositedMoney then return nil end
    if not Enum or not Enum.BankType or not Enum.BankType.Account then return nil end
    local ok, amount = pcall(C_Bank.FetchDepositedMoney, Enum.BankType.Account)
    if ok and type(amount) == "number" then
        return amount
    end
    return nil
end

local function UpdateAllData()
    -- Ensure database integrity before updates
    if not ValidateAndRestoreData() then
        DebugPrint("Database validation failed during full update")
    end
    
    -- Update gold and PvP item level
    local playerName = UnitName("player") or "Unknown"
    local realmName = GetRealmName() or "Unknown"
    local charKey = playerName .. "-" .. realmName
    PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}
    
    -- Update last seen timestamp
    PVPHUB_DB[charKey].lastSeen = GetServerTime()

    -- Get gold
    PVPHUB_DB[charKey].gold = GetMoney() or 0

    -- Get Warband Bank gold (account-wide, see FetchWarbandGold)
    local warbandGold = FetchWarbandGold()
    if warbandGold then
        PVPHUB_SETTINGS.warbandGold = warbandGold
    end

    -- GetAverageItemLevel returns: overall average, equipped average, PvP average.
    -- Blizzard reads the PvP value the same way (LFGList.lua: `local _, _,
    -- avgItemLevelPvP = GetAverageItemLevel()`).
    --
    -- This block used to try five "methods" in sequence. Three of them were
    -- dead: PaperDollFrame_GetEffectiveItemLevel and C_PvP.GetAverageItemLevel
    -- do not exist in 12.1, and CharacterStatsPane.ItemLevelFrame.pvpItemLevel
    -- is not a real field — so the only fallback that could ever run was a
    -- hardcoded 1.0884 scaling factor that silently went stale every season.
    -- The first method already returns the real value.
    local avgItemLevel, avgItemLevelEquipped, avgItemLevelPvP = GetAverageItemLevel()
    PVPHUB_DB[charKey].itemLevel = avgItemLevelEquipped or avgItemLevel or 0

    local pvpItemLevel = 0
    if avgItemLevelPvP and avgItemLevelPvP > 0 then
        pvpItemLevel = math.floor(avgItemLevelPvP + 0.5)
    end
    PVPHUB_DB[charKey].pvpItemLevel = pvpItemLevel

    UpdateCurrencyData()
    C_Timer.After(0.5, UpdatePvPRatings)
    C_Timer.After(1.0, UpdateMMRData) -- Update MMR data after PvP ratings
    PVPHUB.RefreshUI()
end

-- Throttling system to prevent spam updates
local lastUpdateTime = 0
local updateThrottle = 2 -- Minimum 2 seconds between updates
local pendingThrottledUpdate = false

local function ThrottledUpdate()
    local currentTime = GetTime()
    local elapsed = currentTime - lastUpdateTime
    if elapsed < updateThrottle then
        -- Queue one deferred update so the final state is never dropped
        if not pendingThrottledUpdate then
            pendingThrottledUpdate = true
            C_Timer.After(updateThrottle - elapsed, function()
                pendingThrottledUpdate = false
                lastUpdateTime = GetTime()
                UpdateAllData()
            end)
        end
        return
    end
    lastUpdateTime = currentTime
    UpdateAllData()
end

PVPHUB.frame:RegisterEvent("PLAYER_LOGIN")
PVPHUB.frame:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
PVPHUB.frame:RegisterEvent("PLAYER_ENTERING_WORLD")
PVPHUB.frame:RegisterEvent("PVP_RATED_STATS_UPDATE")
PVPHUB.frame:RegisterEvent("BAG_UPDATE_DELAYED")
PVPHUB.frame:RegisterEvent("ADDON_LOADED")
PVPHUB.frame:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
PVPHUB.frame:RegisterEvent("PLAYER_MONEY")  -- Fires immediately when gold changes
-- Add PvP-specific events for better arena/BG detection
PVPHUB.frame:RegisterEvent("UPDATE_BATTLEFIELD_STATUS")
PVPHUB.frame:RegisterEvent("PVP_MATCH_ACTIVE")
PVPHUB.frame:RegisterEvent("PVP_MATCH_INACTIVE")
PVPHUB.frame:RegisterEvent("PVP_MATCH_COMPLETE")
PVPHUB.frame:RegisterEvent("UI_SCALE_CHANGED")
-- Add combat events for combat-aware window opening
PVPHUB.frame:RegisterEvent("PLAYER_REGEN_DISABLED")
PVPHUB.frame:RegisterEvent("PLAYER_REGEN_ENABLED")
-- Last chance to snapshot the session before SavedVariables are written out.
PVPHUB.frame:RegisterEvent("PLAYER_LOGOUT")

-- Runs one login-init step in its own pcall so a failure partway through
-- ADDON_LOADED (a bad font file, a malformed SavedVariables entry, etc.)
-- only skips that one step instead of silently aborting every step after it
-- for the rest of the session.
local function SafeInitStep(label, fn)
    local ok, err = pcall(fn)
    if not ok then
        PVPHubPrint("|cffff0000[PVP HUB]|r Startup step \"" .. label .. "\" failed: " .. tostring(err))
    end
end

PVPHUB.frame:HookScript("OnEvent", function(self, event, ...)
    -- Capture the arguments before the pcall
    local args = {...}
    
    -- Protect against addon conflicts and taint issues
    local success, errorMsg = pcall(function()
        if event == "ADDON_LOADED" then
            local addonName = args[1]
            if addonName == "PVPHUB" then
                -- Each step below runs in its own pcall via SafeInitStep so a
                -- failure partway through login init can't silently skip the
                -- rest of initialization for the whole session — only that
                -- one step is skipped, and it's reported in chat.
                SafeInitStep("cleanup test data", function()
                    -- One-time cleanup: remove injected test characters
                    if not PVPHUB_SETTINGS.cleanedTestData_v1 then
                        local testChars = { "Sünde-Silvermoon", "Veryrare-Silvermoon", "Xehanort-Silvermoon" }
                        for _, key in ipairs(testChars) do
                            if PVPHUB_DB then PVPHUB_DB[key] = nil end
                        end
                        PVPHUB_SETTINGS.cleanedTestData_v1 = true
                    end
                end)

                SafeInitStep("validate data integrity", function()
                    -- Validate data integrity on addon load
                    ValidateAndRestoreData()
                end)

                SafeInitStep("DB schema versioning", function()
                    -- DB schema versioning: increment CURRENT_DB_VERSION when the
                    -- character data structure changes between releases.
                    -- Add a migration block (if PVPHUB_DB.__dbVersion < N then ... end)
                    -- before bumping the constant so existing users upgrade cleanly.
                    local CURRENT_DB_VERSION = 4
                    PVPHUB_DB.__dbVersion = PVPHUB_DB.__dbVersion or 0

                    if PVPHUB_DB.__dbVersion < 4 then
                        -- One-time cleanup for anyone who hit the old bug before
                        -- ClearCharacterSeasonData existed: the season-data reset
                        -- (automatic boundary detection or "Start Fresh") used to
                        -- clear bracketStats/wlData/etc. but not the legacy flat
                        -- rating fields (rating2v2/rating3v3/ratingRBG/
                        -- ratingShuffle/ratingBlitz) that the UI actually reads.
                        --
                        -- Earlier versions of this migration (v2, v3) gated on
                        -- "is bracketStats nil", but that signal doesn't survive
                        -- a respec: ratingShuffle/ratingBlitz are stored per spec
                        -- (specID -> rating), and SaveBracketStats only ever
                        -- refreshes the CURRENTLY active spec's slot — a fresh
                        -- game on the new spec repopulates bracketStats entirely,
                        -- masking the fact that the OLD spec's slot in the same
                        -- table is untouched leftover from before the reset.
                        --
                        -- Each bracketStats entry carries its own `season` tag,
                        -- so instead compare per-slot: a legacy value survives
                        -- only if bracketStats has a same-season entry backing
                        -- it specifically (per bracket for 2v2/3v3/RBG, per
                        -- spec for Shuffle/Blitz) — anything else is leftover.
                        local currentSeason = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
                        if currentSeason > 0 then
                            for charKey, cdata in pairs(PVPHUB_DB) do
                                if type(cdata) == "table" and charKey ~= "settings" then
                                    local bs = cdata.bracketStats

                                    for _, key in ipairs({"rating2v2", "rating3v3", "ratingRBG"}) do
                                        local entry = type(bs) == "table" and bs[key]
                                        local isFresh = type(entry) == "table" and entry.season == currentSeason
                                        if not isFresh then
                                            cdata[key] = nil
                                        end
                                    end

                                    for _, key in ipairs({"ratingShuffle", "ratingBlitz"}) do
                                        local legacy = cdata[key]
                                        if type(legacy) == "table" then
                                            local bsBracket = type(bs) == "table" and bs[key]
                                            for specID in pairs(legacy) do
                                                local entry = type(bsBracket) == "table" and bsBracket[specID]
                                                local isFresh = type(entry) == "table" and entry.season == currentSeason
                                                if not isFresh then
                                                    legacy[specID] = nil
                                                end
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end

                    PVPHUB_DB.__dbVersion = CURRENT_DB_VERSION
                end)

                SafeInitStep("GUID rename/transfer migration", function()
                    -- GUID-based rename/transfer detection.
                    -- Store the current character's GUID so future sessions can detect
                    -- if the character was renamed or server-transferred between logins.
                    local playerGUID = UnitGUID("player")
                    local charKey = GetFullName()
                    if playerGUID and charKey and charKey ~= "" and charKey ~= "-" then
                        PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}
                        PVPHUB_DB[charKey].guid = playerGUID
                        -- Scan for a stale entry under the old name/realm
                        for oldKey, oldData in pairs(PVPHUB_DB) do
                            if oldKey ~= charKey
                               and oldKey ~= "__dbVersion"
                               and type(oldData) == "table"
                               and oldData.guid == playerGUID then
                                -- Merge: copy fields the new key doesn't already have
                                for k, v in pairs(oldData) do
                                    if PVPHUB_DB[charKey][k] == nil then
                                        PVPHUB_DB[charKey][k] = v
                                    end
                                end
                                PVPHUB_DB[oldKey] = nil
                                PVPHubPrint("|cff00ff00[PVPHUB]|r Character data migrated from " .. oldKey .. " to " .. charKey .. ".")
                                break
                            end
                        end
                    end
                end)

                SafeInitStep("rebuild hidden character set", function()
                    -- Build hidden character hash set for O(1) lookups
                    RebuildHiddenSet()
                end)

                SafeInitStep("register bundled fonts", function()
                    -- Initialise the shared data font from saved settings.
                    -- Register PVPHUB's bundled fonts with LibSharedMedia so they always
                    -- appear in the font picker regardless of what other addons are installed.
                    if LibStub then
                        local LSM = LibStub("LibSharedMedia-3.0", true)
                        if LSM then
                            local base = "Interface\\AddOns\\PVPHUB\\media\\fonts\\"
                            local bundled = {
                                { "PVP - Expressway",           "Expressway.ttf"          },
                                { "PVP - Prototype",            "Prototype.ttf"           },
                                { "PVP - Accidental Presidency","AccidentalPresidency.ttf"},
                                { "PVP - Oswald Bold",          "Oswald-Bold.ttf"         },
                                { "PVP - Avant Garde",          "AvantGarde.ttf"          },
                            }
                            -- Only register fonts whose TTF files actually exist on disk.
                            -- SetFont returns false (not an error) for missing files, so we
                            -- use a throwaway FontString to validate before registering.
                            local _validationFS = UIParent:CreateFontString(nil, "ARTWORK")
                            local validBundled = {}
                            for _, entry in ipairs(bundled) do
                                local path = base .. entry[2]
                                local ok, result = pcall(function() return _validationFS:SetFont(path, 12) end)
                                if ok and result then
                                    LSM:Register("font", entry[1], path)
                                    table.insert(validBundled, entry)
                                end
                            end
                            _validationFS:Hide()
                            -- Store for GetAvailableFonts / GetFontPath (only valid entries)
                            PVPHUB.bundledFonts = validBundled
                            PVPHUB.bundledFontBase = base
                        end
                    end
                end)

                SafeInitStep("schedule font apply", function()
                    -- Must run after SavedVariables are loaded so selectedFont is ready.
                    -- Deferred by one tick so LSM (OptionalDep) is guaranteed to be fully loaded.
                    C_Timer.After(0, function()
                        local sel  = (PVPHUB_SETTINGS and PVPHUB_SETTINGS.selectedFont) or "Friz Quadrata TT"
                        local size = 12
                        local path
                        if LibStub then
                            local LSM = LibStub("LibSharedMedia-3.0", true)
                            if LSM then
                                local ok, p = pcall(function() return LSM:Fetch("font", sel) end)
                                if ok and p then path = p end
                            end
                        end
                        local _b = {["Friz Quadrata TT"]="Fonts\\FRIZQT__.TTF",["Arial Narrow"]="Fonts\\ARIALN.TTF",["Morpheus"]="Fonts\\MORPHEUS.TTF",["Skurri"]="Fonts\\skurri.ttf"}
                        path = path or _b[sel] or "Fonts\\FRIZQT__.TTF"
                        PVPHUB.currentFontPath = path
                        PVPHUB.dataFont:SetFont(path, size, "OUTLINE")
                    end)
                end)

                SafeInitStep("migrate Ungrouped group name", function()
                    -- Migration: Rename "Ungrouped" to "No Group" in existing saved data
                    if PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.groups then
                        for _, group in ipairs(PVPHUB_SETTINGS.characterGroups.groups) do
                            if group.name == "Ungrouped" then
                                group.name = "No Group"
                            end
                        end
                    end
                end)

                SafeInitStep("initialize MMR data", function()
                    -- Initialize MMR data
                    UpdateMMRData()
                end)

                SafeInitStep("prewarm spec lookup table", function()
                    -- GetSpecLookup() lazily loops every specID (60-1500) on its
                    -- first call. Left alone, that first call lands inside
                    -- TrackMMRChange right as an arena/BG match ends — the worst
                    -- possible moment for a synchronous API burst. Prewarm it
                    -- here instead, a few seconds after login, well before any
                    -- match could finish.
                    C_Timer.After(5, GetSpecLookup)
                end)

                SafeInitStep("schedule PvP data refresh", function()
                    -- Force refresh PvP data to prevent stale ratings from previous characters
                    C_Timer.After(1, function()
                        RequestRatedInfo()
                        -- Refresh the UI after requesting fresh data
                        C_Timer.After(0.5, function()
                            PVPHUB_RefreshUI()
                        end)
                    end)
                end)

                SafeInitStep("clean up dummy character data", function()
                    -- Clean up any dummy/example data from testing
                    if PVPHUB_DB["Shadowmage-Stormrage"] then
                        PVPHUB_DB["Shadowmage-Stormrage"] = nil
                    end
                    if PVPHUB_DB["Holyknight-TichondiusDemoExampleData"] then
                        PVPHUB_DB["Holyknight-TichondiusDemoExampleData"] = nil
                    end
                end)

                SafeInitStep("clean up dummy MMR history", function()
                    -- Clean up any existing dummy MMR history data for current character
                    local charKey = GetFullName()
                    if charKey and PVPHUB_DB[charKey] and PVPHUB_DB[charKey].mmrHistory then
                        -- Check if there are suspicious dummy entries (0 MMR changes)
                        for bracketKey, history in pairs(PVPHUB_DB[charKey].mmrHistory) do
                            local allZeroes = true
                            for _, match in ipairs(history) do
                                if match.mmrChange ~= 0 or match.preMatchMMR ~= 0 or match.postMatchMMR ~= 0 then
                                    allZeroes = false
                                    break
                                end
                            end
                            -- Remove histories that are all dummy/zero data
                            if allZeroes then
                                PVPHUB_DB[charKey].mmrHistory[bracketKey] = {}
                            end
                        end
                    end
                end)

                SafeInitStep("initialize settings defaults", function()
                    -- Initialize settings with protection
                    PVPHUB_SETTINGS = PVPHUB_SETTINGS or {
                        visibleColumns = {
                            character = true,
                            honor = true,
                            conquest = true,
                            bloodstones = true,
                            rating2v2 = true,
                            rating3v3 = true,
                            ratingShuffle = true,
                            ratingBlitz = true,
                            ratingRBG = true,
                            delete = true
                        },
                        compactMode = {
                            enabled = false,
                            selectedChars = {},
                            showRatings = {
                                rating2v2 = true,
                                rating3v3 = true,
                                ratingShuffle = true,
                                ratingBlitz = false,
                                ratingRBG = false
                            }
                        },
                        colorTheme = "BLUE", -- Default theme
                        welcomeShown = false -- Track if welcome popup has been shown
                    }
                    if not PVPHUB_SETTINGS.colorTheme then
                        PVPHUB_SETTINGS.colorTheme = "BLUE"
                    end
                    if not PVPHUB_SETTINGS.mainWindow then
                        PVPHUB_SETTINGS.mainWindow = {}
                    end
                    if PVPHUB_SETTINGS.mainWindow.roundedFrame == nil then
                        PVPHUB_SETTINGS.mainWindow.roundedFrame = true
                    end
                    -- Ensure scale settings exist
                    if not PVPHUB_SETTINGS.windowScale then
                        PVPHUB_SETTINGS.windowScale = 1.0
                    end
                    if not PVPHUB_SETTINGS.compactWindowScale then
                        PVPHUB_SETTINGS.compactWindowScale = 1.0
                    end
                end)

                SafeInitStep("apply theme and refresh windows", function()
                    ApplyTheme()
                    RefreshAllWindows()
                end)

                SafeInitStep("backfill settings defaults for upgrades", function()
                    if not PVPHUB_SETTINGS.compactMode then
                        PVPHUB_SETTINGS.compactMode = {
                            enabled = false,
                            selectedChars = {},
                            showRatings = {
                                rating2v2 = true,
                                rating3v3 = true,
                                ratingShuffle = true,
                                ratingBlitz = false,
                                ratingRBG = false
                            }
                        }
                    end
                    local defaultColumns = {
                        character = true,
                        honor = true,
                        conquest = true,
                        bloodstones = true,
                        rating2v2 = true,
                        rating3v3 = true,
                        ratingShuffle = true,
                        ratingBlitz = true,
                        ratingRBG = true,
                        delete = true
                    }
                    for column, default in pairs(defaultColumns) do
                        if PVPHUB_SETTINGS.visibleColumns[column] == nil then
                            PVPHUB_SETTINGS.visibleColumns[column] = default
                        end
                    end
                end)

                -- The "PVPHUB Updated!" popup's feature list (modules/popups.lua
                -- ShowUpdatePopup's `changes` table) is hand-curated, not
                -- generated from CHANGELOG.txt, and currently describes what
                -- shipped in 6.6.0. Only show it when landing on that exact
                -- version - a silent bug-fix release (like 6.6.3) has no new
                -- content, and re-showing an older list would misrepresent old
                -- features as new. Bump this string when `changes` is next
                -- rewritten for an actual feature announcement. (6.7.0
                -- deliberately ships without a popup.)
                -- 7.0: the popup announces 7.0 (the card view). It's shown
                -- once (updatePopupShownFor) on any version from 7.0 on, so
                -- a player updating from 6.x straight to 7.1 still gets it
                -- and one who already saw it on 7.0 doesn't again.
                local UPDATE_POPUP_CONTENT_VERSION = "7.0"

                SafeInitStep("welcome/update popup", function()
                    local currentVersion = C_AddOns.GetAddOnMetadata("PVPHUB", "Version") or "Unknown"
                    local function AtLeast(version, minimum)
                        local a, b = version:match("^(%d+)%.(%d+)")
                        local c, d = minimum:match("^(%d+)%.(%d+)")
                        a, b, c, d = tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0, tonumber(d) or 0
                        return a > c or (a == c and b >= d)
                    end
                    if not PVPHUB_SETTINGS.welcomeShown then
                        -- Fresh install: show welcome, record version, skip update popup
                        PVPHUB_SETTINGS.lastSeenVersion = currentVersion
                        PVPHUB_SETTINGS.updatePopupShownFor = UPDATE_POPUP_CONTENT_VERSION
                        C_Timer.After(1, function()
                            PVPHUB:ShowWelcomePopup()
                        end)
                    elseif PVPHUB_SETTINGS.lastSeenVersion ~= currentVersion then
                        PVPHUB_SETTINGS.lastSeenVersion = currentVersion
                        if AtLeast(currentVersion, UPDATE_POPUP_CONTENT_VERSION)
                           and PVPHUB_SETTINGS.updatePopupShownFor ~= UPDATE_POPUP_CONTENT_VERSION then
                            PVPHUB_SETTINGS.updatePopupShownFor = UPDATE_POPUP_CONTENT_VERSION
                            C_Timer.After(2, function()
                                PVPHUB:ShowUpdatePopup(currentVersion)
                            end)
                        end
                    end
                end)

                -- One-time emergency recovery for anyone hit by the
                -- v6.6.0-6.6.2 cap-based season-wipe bug (see
                -- FindRecoverableSeasonData / CHANGELOG v6.6.3). Applied
                -- automatically rather than behind a confirmation popup -
                -- it's already restricted to nil-only fills within a 7-day
                -- window, so there's nothing for a popup to gate. Runs at
                -- most once ever, on its own flag independent of the
                -- welcome/update version check above.
                SafeInitStep("emergency season-data recovery", function()
                    if not PVPHUB_SETTINGS.seasonDataRecoveryAppliedV663 then
                        PVPHUB_SETTINGS.seasonDataRecoveryAppliedV663 = true
                        local plan = FindRecoverableSeasonData()
                        if plan then
                            local restored = ApplyRecoveredSeasonData(plan)
                            if restored > 0 then
                                C_Timer.After(2, function()
                                    PVPHubPrint(string.format(
                                        "|cff00ff00[PVPHUB]|r A recent bug cleared some season data (ratings, win/loss records, match history) — restored it from backup for %d character(s).",
                                        restored))
                                    RefreshAllWindows()
                                end)
                            end
                        end
                    end
                end)

                SafeInitStep("schedule compact window auto-open", function()
                    if PVPHUB_SETTINGS.compactWindowStayOpen and not PVPHUB_SETTINGS.disableStreamerMode then
                        C_Timer.After(1, function()
                            PVPHUB:CreateCompactWindow()
                        end)
                    end
                end)

                SafeInitStep("schedule title tracker restore", function()
                    -- Restore the floating title tracker (no-ops if nothing is
                    -- ticked "track" in PVPHUB_SETTINGS.trackedTitles).
                    C_Timer.After(1, function()
                        if PVPHUB.UpdateTitleTracker then PVPHUB:UpdateTitleTracker() end
                    end)
                end)

                SafeInitStep("schedule initial backup", function()
                    -- Create initial backup after settings load
                    C_Timer.After(3, CreateDataBackup)
                    -- Archive snapshot (self-throttled to at most one per
                    -- ARCHIVE_MIN_GAP, so logging several alts in a row keeps
                    -- one entry rather than flushing the whole archive).
                    -- Delayed so the roster has been populated first.
                    C_Timer.After(10, function() ArchiveSnapshot("daily") end)
                end)

                PVPHubPrint("|cffff0000[PVP HUB]|r Addon loaded!")
            end
    elseif event == "PLAYER_SPECIALIZATION_CHANGED" then
        -- Handle spec changes - simple version without notification system
        local charKey = GetFullName()
        if charKey and charKey ~= "" and charKey ~= "-" and not PVPHUB_IGNORED[charKey] then
            PVPHUB_DB[charKey] = PVPHUB_DB[charKey] or {}
            
            local specIndex = GetSpecIndex()
            if specIndex then
                local okSpec, specID = pcall(GetSpecInfo, specIndex)
                if okSpec and specID and specID > 0 then
                    -- Update spec information
                    PVPHUB_DB[charKey].specID = specID
                    PVPHUB_DB[charKey].lastActiveSpecID = specID

                    -- Update spec name and icon
                    local _si = GetCachedSpecInfo(specID)
                    if _si then
                        PVPHUB_DB[charKey].specName = _si.name
                        PVPHUB_DB[charKey].specIcon = _si.icon
                    end

                    -- Pre-initialize per-spec rating slots for the new spec to 0 if this
                    -- spec has never been seen before.  This prevents the display from
                    -- falling back to a different spec's rating while waiting for the server.
                    for _, bkey in ipairs({"ratingShuffle", "ratingBlitz"}) do
                        if type(PVPHUB_DB[charKey][bkey]) ~= "table" then
                            PVPHUB_DB[charKey][bkey] = {}
                        end
                        if PVPHUB_DB[charKey][bkey][specID] == nil then
                            PVPHUB_DB[charKey][bkey][specID] = 0
                        end
                    end

                    -- Record when the spec changed so PVP_RATED_STATS_UPDATE handlers
                    -- can skip writing stale old-spec data into the new spec's slot.
                    PVPHUB._specChangeTime = GetTime()
                    -- Cache is untrustworthy until the server sends fresh data.
                    PVPHUB._pvpCacheReady   = false

                    -- Ask the server for fresh bracket stats for the new spec.
                    -- PVP_RATED_STATS_UPDATE fires when the server responds and its
                    -- handler already calls UpdatePvPRatings() with the correct data.
                    -- The delayed call below is a fallback only; the 3.5s delay
                    -- ensures the server has responded and the client-side
                    -- GetPersonalRatedInfo() cache is no longer stale.
                    RequestRatedInfo()
                    -- Do NOT call UpdatePvPRatings() directly here: the client cache
                    -- may still be stale at 3.5s if only one PVP_RATED_STATS_UPDATE
                    -- fired (within the 1.5s stale window).  Re-request instead to
                    -- force the server to send a fresh response, which the
                    -- PVP_RATED_STATS_UPDATE handler will then persist correctly.
                    C_Timer.After(3.5, function()
                        RequestRatedInfo()
                    end)

                    -- Refresh windows if they're open
                    PVPHUB_RefreshUI()
                end
            end
        end
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- On every new character session the client cache may hold stale data from
        -- the previous character; block per-spec writes until the server confirms.
        -- We intentionally do NOT wipe stored per-spec tables: the last known values
        -- are shown while waiting for PVP_RATED_STATS_UPDATE, which is correct UX.
        -- The _pvpCacheReady flag ensures no stale data gets written before the
        -- server responds. PVP_RATED_STATS_UPDATE will overwrite any stale values.
        PVPHUB._pvpCacheReady = false

        -- Fallback: if PVP_RATED_STATS_UPDATE never fires (e.g. fresh character
        -- with no PvP history), unblock writes after 8s so data isn't silently
        -- dropped the entire session.
        C_Timer.After(8, function()
            if not PVPHUB._pvpCacheReady then
                PVPHUB._pvpCacheReady = true
            end
        end)

        local enteringPvP = IsInActivePvP()

        -- Force refresh PvP data to ensure current character's ratings are loaded.
        -- Skip when entering a PvP instance: ratings haven't changed yet, and the
        -- UI rebuild (UpdateContent) would cause visible row flashing + stutter.
        -- PVP_RATED_STATS_UPDATE fires after the match and triggers the real update.
        if not enteringPvP then
            C_Timer.After(1, function()
                RequestRatedInfo()
                -- Refresh the UI after requesting fresh data
                C_Timer.After(0.5, function()
                    UpdateMMRData()
                    PVPHUB_RefreshUI()
                end)
            end)
        end

        -- Handle arena/BG detection for compact window hiding.
        -- When entering a PvP instance, hide the compact window immediately using
        -- the already-confirmed enteringPvP value — no delay needed, and a delay
        -- is the cause of the visible 0.5 s "flash" the user sees on arena zone-in.
        if enteringPvP and PVPHUB_SETTINGS and PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.hideInPvP then
            if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
                PVPHUB._compactWindowWasOpenBeforePvP = true
                PVPHUB.compactWindow:Hide()
            end
        end

        -- Delayed check handles: (1) zone-out restoration, (2) edge cases where
        -- IsInInstance() wasn't ready at T=0, (3) re-show when hideInPvP is off.
        C_Timer.After(0.5, function()
            if PVPHUB_SETTINGS and PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.hideInPvP then
                local isInActivePvP = IsInActivePvP()

                if isInActivePvP then
                    -- Belt-and-suspenders: hide in case the immediate check above missed it
                    -- (e.g. IsInInstance() was not yet updated at T=0 in some clients).
                    if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
                        PVPHUB._compactWindowWasOpenBeforePvP = true
                        PVPHUB.compactWindow:Hide()
                    end
                else
                    -- Leaving active PvP - restore compact window if it was open before
                    if PVPHUB._compactWindowWasOpenBeforePvP then
                        PVPHUB:CreateCompactWindow()
                    end
                    PVPHUB._compactWindowWasOpenBeforePvP = false
                end
            elseif PVPHUB_SETTINGS.compactWindowStayOpen and not PVPHUB_SETTINGS.disableStreamerMode then
                -- General zone transition (hideInPvP off): re-show the compact window
                -- if it should be open but is currently hidden (e.g. screen reload edge case).
                if PVPHUB.compactWindow and not PVPHUB.compactWindow:IsShown() then
                    PVPHUB:CreateCompactWindow()
                end
            end
        end)

        -- Normal data update — skip when entering a PvP instance to prevent
        -- UpdateContent() from tearing down and rebuilding all row frames mid-load.
        if not enteringPvP then
            ThrottledUpdate()
        end
    elseif event == "UPDATE_BATTLEFIELD_STATUS" or event == "PVP_MATCH_ACTIVE" or event == "PVP_MATCH_INACTIVE" then
        -- Handle real-time PvP status changes for compact window hiding
        if PVPHUB_SETTINGS and PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.hideInPvP then
            C_Timer.After(0.1, function() -- Small delay to ensure APIs are updated
                local isInActivePvP = IsInActivePvP()
                
                if isInActivePvP then
                    -- Entering active PvP - hide compact window
                    if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
                        PVPHUB._compactWindowWasOpenBeforePvP = true
                        PVPHUB.compactWindow:Hide()
                    end
                else
                    -- Leaving active PvP - restore compact window if it was open before
                    if PVPHUB._compactWindowWasOpenBeforePvP then
                        PVPHUB:CreateCompactWindow()
                    end
                    PVPHUB._compactWindowWasOpenBeforePvP = false
                end
            end)
        end
        -- Snapshot Solo Shuffle round stats at the start of each lobby's first round.
        -- PVP_MATCH_ACTIVE fires once per round (6 times), so only snapshot when we
        -- are NOT already tracking a lobby (_shuffleLobbyActive == false).
        if event == "PVP_MATCH_ACTIVE" then
            local isSoloShuffle = C_PvP.IsRatedSoloShuffle and C_PvP.IsRatedSoloShuffle()
            if isSoloShuffle and not PVPHUB._shuffleLobbyActive then
                PVPHUB._shuffleLobbyActive        = true
                PVPHUB._shuffleRecordedThisLobby  = false
                PVPHUB._earlyExitScoreInfo        = nil  -- discard any stale early-exit data from prior lobby
                PVPHUB._shufflePreLobbyPlayed = select(12, GetPersonalRatedInfo(7)) or 0
                PVPHUB._shufflePreLobbyWon    = select(13, GetPersonalRatedInfo(7)) or 0
                SavePreLobbySnapshot(GetFullName(), PVPHUB._shufflePreLobbyPlayed, PVPHUB._shufflePreLobbyWon)
            end
        end
    elseif event == "PVP_MATCH_COMPLETE" then
        -- Reset cache readiness immediately.  The server will push fresh stats
        -- via PVP_RATED_STATS_UPDATE; until then, any bracketStats/wlData writes
        -- would contain pre-match numbers.  PVP_RATED_STATS_UPDATE sets
        -- _pvpCacheReady=true again and triggers the authoritative save.
        PVPHUB._pvpCacheReady = false
        -- args[1]=winner, args[2]=duration (from event payload per API docs)
        -- Pass winner directly so TrackMMRChange never needs GetBattlefieldWinner()
        local eventWinner = (args[1] ~= nil and args[1] < 4) and args[1] or 0
        PVPHUB._lastEventWinner = eventWinner  -- persisted for PVP_RATED_STATS_UPDATE retry path
        -- Snapshot bracket + scoreInfo RIGHT NOW while we are still inside the
        -- match instance.  If the player clicks "Leave Match" before the 0.5 s
        -- timer fires, C_PvP.GetActiveMatchBracket() and GetScoreInfoByPlayerGuid
        -- both return nil in the new zone.  The snapshot lets TrackMMRChange
        -- recover the data and still record the match.
        PVPHUB._lastMatchBracket = C_PvP.GetActiveMatchBracket and C_PvP.GetActiveMatchBracket()
        local _snapGUID = UnitGUID("player")
        if _snapGUID then
            local _ok, _si = pcall(C_PvP.GetScoreInfoByPlayerGuid, _snapGUID)
            PVPHUB._pendingMatchScoreInfo    = (_ok and _si) and _si or nil
            -- Store ratingChange separately: the live API re-called at +0.5s can return
            -- stale 0 after the player leaves the arena, causing Guard 2 to wrongly skip
            -- the final shuffle round. The value here (at PVP_MATCH_COMPLETE time) is
            -- authoritative per Blizzard's own UI which reads it with no delay.
            PVPHUB._pendingMatchRatingChange = (_ok and _si) and (_si.ratingChange or 0) or nil
        else
            PVPHUB._pendingMatchScoreInfo    = nil
            PVPHUB._pendingMatchRatingChange = nil
        end
        -- Pre-arm shuffle round tracking BEFORE the async timers fire.
        -- Without this, PVP_RATED_STATS_UPDATE can arrive at ~+0.35s (before
        -- TrackMMRChange's +0.5s) while the flag is still false, causing the
        -- deferred patching block to be skipped entirely.
        if PVPHUB._shuffleLobbyActive then
            PVPHUB._pendingShuffleRoundCompute = true
            PVPHUB._shuffleFreshRounds = nil
        end
        C_Timer.After(0.5, function() TrackMMRChange(0, eventWinner) end)
        -- Ask server for fresh ratings; PVP_RATED_STATS_UPDATE will fire when
        -- the server responds and its handler will do the authoritative save.
        C_Timer.After(0.3, function() RequestRatedInfo() end)
    elseif event == "UI_SCALE_CHANGED" then
        -- Adjust window sizes when UI scale changes to ensure they fit on screen
        C_Timer.After(0.2, function() -- Small delay to ensure UI scale has been applied
            local success, errorMsg = pcall(function()
                if PVPHUB.window then
                    AdjustWindowToScreen(PVPHUB.window)
                end
                if PVPHUB.compactWindow then
                    AdjustWindowToScreen(PVPHUB.compactWindow)
                end
            end)
            if not success then
                print("|cffff0000[PVPHUB Error]|r UI Scale adjustment error: " .. tostring(errorMsg))
            end
        end)
    elseif event == "PVP_RATED_STATS_UPDATE" then
        -- Server confirmed updated ratings.  Only mark cache as ready once we are
        -- past the spec-change stale window (pvp_tracking's handler fires first and
        -- also sets this flag, but we mirror it here for correctness).
        local tooSoon = PVPHUB._specChangeTime and (GetTime() - PVPHUB._specChangeTime) < 1.5
        if not tooSoon then
            PVPHUB._pvpCacheReady = true
        end
        UpdatePvPRatings()
        ThrottledUpdate()
        -- Patch the most recent Shuffle history record with per-lobby round W/L.
        -- We compare current season totals to the snapshot taken at lobby start.
        -- Two timing paths are handled:
        --   A) This event fires BEFORE TrackMMRChange (+0.5s): cache rounds in
        --      _shuffleFreshRounds; TrackMMRChange will consume it when it runs.
        --   B) This event fires AFTER TrackMMRChange: patch hist[#hist] directly.
        if PVPHUB._pendingShuffleRoundCompute then
            PVPHUB._pendingShuffleRoundCompute = false
            local charKey = GetFullName()
            if charKey and PVPHUB_DB and PVPHUB_DB[charKey] then
                local nowPlayed = select(12, GetPersonalRatedInfo(7)) or 0
                local nowWon    = select(13, GetPersonalRatedInfo(7)) or 0
                local preLobbyPlayed, preLobbyWon = GetPreLobbySnapshot(charKey)
                local roundsWon    = math.max(0, nowWon    - (preLobbyWon    or 0))
                local roundsPlayed = math.max(0, nowPlayed - (preLobbyPlayed or 0))
                local roundsLost   = math.max(0, roundsPlayed - roundsWon)
                if roundsPlayed >= 1 and roundsPlayed <= 6 then
                    local hist = PVPHUB_DB[charKey].mmrHistory and PVPHUB_DB[charKey].mmrHistory.ratingShuffle
                    -- Path B: a record for THIS lobby already exists — patch it.
                    -- Guard with a 10-second timestamp window to avoid patching a
                    -- previous match's record when Guard 2 prematurely skipped round 6.
                    local latestIsNew = hist and #hist > 0
                                        and hist[#hist].roundsWon == nil
                                        and hist[#hist].timestamp
                                        and (GetServerTime() - hist[#hist].timestamp) < 10
                    if latestIsNew then
                        hist[#hist].roundsWon  = roundsWon
                        hist[#hist].roundsLost = roundsLost
                        PVPHubPrint("|cff00ff00[PVPHUB]|r Match recorded!")
                        PVPHUB._shuffleLobbyActive = false
                        ClearPreLobbySnapshot(charKey)
                    else
                        -- Path A: TrackMMRChange hasn't created the record yet
                        -- (either it fires later at +0.5s, or Guard 2 skipped it because
                        -- scoreInfo.ratingChange was still 0 when it ran).
                        -- Store the round data and schedule a retry so the record gets created.
                        PVPHUB._shuffleFreshRounds = { won = roundsWon, lost = roundsLost }
                        if PVPHUB._shuffleLobbyActive then
                            C_Timer.After(0.1, function()
                                TrackMMRChange(0, PVPHUB._lastEventWinner)
                            end)
                        end
                    end
                else
                    -- Delta out of range (snapshot mismatch). Clear lobby state
                    -- to avoid blocking the next lobby's snapshot capture.
                    PVPHUB._shuffleLobbyActive = false
                    ClearPreLobbySnapshot(charKey)
                end
            end
        end
    elseif event == "PLAYER_LOGOUT" then
        -- The corruption backup is throttled to once per 5 minutes, so the
        -- last few minutes of a session would otherwise be missing from it.
        -- Forcing one here guarantees there is always a snapshot from the end
        -- of the session to fall back on.
        CreateDataBackup(true)
        -- Also offer the archive a dated entry. Self-throttled, so this only
        -- lands when the newest one is already a day old.
        ArchiveSnapshot("logout")
        -- A reload or logout with the window open doesn't hide it first
        if PVPHUB.window and PVPHUB.window:IsShown() and PVPHUB.window.SaveWindowPos then
            PVPHUB.window:SaveWindowPos()
        end
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- Player entered combat - mark combat status
        PVPHUB._inCombat = true
    elseif event == "PLAYER_MONEY" then
        -- Gold changed — save immediately without a full throttled update
        local playerName = UnitName("player") or "Unknown"
        local realmName  = GetRealmName() or "Unknown"
        local charKey    = playerName .. "-" .. realmName
        if PVPHUB_DB and PVPHUB_DB[charKey] then
            PVPHUB_DB[charKey].gold = GetMoney() or 0
        end
        -- A deposit/withdrawal also changes Warband Bank's balance; catch it
        -- here too instead of waiting for the next full UpdateAllData.
        local warbandGold = FetchWarbandGold()
        if warbandGold then
            PVPHUB_SETTINGS.warbandGold = warbandGold
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        -- Player left combat - mark combat status and check for pending window open
        PVPHUB._inCombat = false
        if PVPHUB._pendingWindowOpen then
            PVPHUB._pendingWindowOpen = false
            -- Open the window after combat ends
            C_Timer.After(0.1, function()
                SlashCmdList["PVPHUB"]("")
            end)
        end
    elseif event == "BAG_UPDATE_DELAYED" then
        -- Skip the throttled update when zoning into a PvP instance.
        -- BAG_UPDATE_DELAYED fires on every zone transition, including arena entry.
        -- Without this guard it triggers UpdateAllData() → PVPHUB_RefreshUI() →
        -- UpdateCompactWindow(), which destroys and recreates all compact rows and
        -- causes the visible flash the user sees when loading into arena.
        if not IsInActivePvP() then
            ThrottledUpdate()
        end
    else
        -- Use throttled updates for other events to prevent spam
        ThrottledUpdate()
    end
    end) -- End pcall
    
    -- Handle any errors to prevent taint
    if not success then
        print("|cffff0000[PVPHUB Error]|r Event handler error: " .. tostring(errorMsg))
    end
end)

-- ═══════════════════════════════════════════════════════════════════════════

-- Keybind localization strings
BINDING_NAME_PVPHUB_TOGGLE = "Toggle PVP HUB Window"

-- Global function for keybind to toggle PVPHUB window
function PVPHUB_ToggleMainWindow()
    -- Use the same logic as the slash command to toggle the main window
    SlashCmdList["PVPHUB"]("")
end

-- IMPORTANT: the client's slash-command registration stops at the FIRST GAP
-- in this numbering (SLASH_PVPHUB1, 2, 3, ...) — keep this list contiguous
-- with no skipped numbers, or everything after the gap silently stops working.
SLASH_PVPHUB1  = "/pvphub"
SLASH_PVPHUB2  = "/ph"
SlashCmdList["PVPHUB"] = function(msg)
    local args = {strsplit(" ", msg or "")}
    local command = args[1] and string.lower(args[1]) or ""

    if command == "compact" or command == "streamer" then
        if PVPHUB_SETTINGS.disableStreamerMode then
            PVPHubPrint("|cffff0000[PVPHUB]|r Streamer Mode is disabled in settings.")
            return
        end
        -- Only update the compact window UI, do not trigger a data refresh
        if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
            PVPHUB.compactWindow:Hide()
        else
            PVPHUB:CreateCompactWindow()
        end
        return
    elseif command == "resethonor" then
        -- Reset honor warnings for testing
        PVPHUB_SETTINGS.honorWarnings = {}
        PVPHubPrint("|cffff0000[PVPHUB]|r Honor warning flags reset! You can now test the 14k honor notification again.")
        return
    elseif command == "fix" then
        -- Restore window to proper size if it got corrupted
        if PVPHUB.window then
            PVPHUB.window:RestoreSize()
            PVPHubPrint("|cffff0000[PVPHUB]|r Window size restored!")
        else
            PVPHubPrint("|cffff0000[PVPHUB]|r Window is not currently open. Use /pvphub to open it first.")
        end
        return
    elseif command == "welcome" then
        -- Reset and show the welcome window for testing
        PVPHUB_SETTINGS.welcomeShown = false
        if PVPHUB.welcomeWindow then
            PVPHUB.welcomeWindow:Hide()
            PVPHUB.welcomeWindow = nil
        end
        PVPHUB:ShowWelcomePopup()
        return
    elseif command == "update" then
        -- Preview the update popup for testing
        if PVPHUB.updateWindow then
            PVPHUB.updateWindow:Hide()
            PVPHUB.updateWindow = nil
        end
        local ver = C_AddOns.GetAddOnMetadata("PVPHUB", "Version") or "?"
        PVPHUB:ShowUpdatePopup(ver)
        return
    elseif command == "resetseason" then
        -- Reset season maximum data for current character
        local playerName = UnitName("player") or "Unknown"
        local realmName = GetRealmName() or "Unknown"
        local charKey = playerName .. "-" .. realmName
        if PVPHUB_DB[charKey] then
            PVPHUB_DB[charKey].conquestWeeklyData = nil
            PVPHUB_DB[charKey].bloodytokensWeeklyData = nil
            PVPHubPrint("|cffff0000[PVPHUB]|r Season maximum data reset! Next update will recalculate from current values.")
            -- Trigger an immediate update
            if PVPHUB.UpdateCurrencyData then
                PVPHUB.UpdateCurrencyData()
            end
            PVPHUB_RefreshUI()
        else
            PVPHubPrint("|cffff0000[PVPHUB]|r No data found for current character.")
        end
        return
    elseif command == "backup" then
        -- Force a snapshot right now, bypassing the once-per-20h spacing.
        -- Two reasons this needs to exist: you may be about to do something
        -- risky and want a known-good point first, and without it a freshly
        -- installed or freshly fixed version can't produce a snapshot to look
        -- at for the better part of a day.
        local before = (type(PVPHUB_DB_ARCHIVE) == "table") and #PVPHUB_DB_ARCHIVE or 0
        ArchiveSnapshot("manual", true)
        local after = (type(PVPHUB_DB_ARCHIVE) == "table") and #PVPHUB_DB_ARCHIVE or 0
        local snap = PVPHUB_DB_ARCHIVE and PVPHUB_DB_ARCHIVE[1]
        if snap then
            PVPHubPrint(string.format(
                "|cff00ff00[PVPHUB]|r Backup created — %d character(s) saved. Now holding %d backup(s). See |cff00ff00/pvphub backups|r.",
                snap.chars or 0, after))
        else
            PVPHubPrint("|cffff0000[PVPHUB]|r Nothing to back up — no character data found.")
        end
        return
    elseif command == "backups" then
        -- List every archived snapshot with its age, reason and how much of it
        -- is actually missing from the live DB right now.
        local archive = PVPHUB_DB_ARCHIVE
        if type(archive) ~= "table" or #archive == 0 then
            PVPHubPrint("|cffff0000[PVPHUB]|r No backups yet. One is taken on login (at most once a day), at logout, and always before any reset.")
            return
        end
        print("|cffff0000[PVPHUB]|r Available backups:")
        for i, snap in ipairs(archive) do
            -- Absolute date, same as the Manage Backups window — you pick a
            -- backup by when it was taken, not by how long ago that was.
            local when = snap.timestamp and date("%d.%m.%Y %H:%M", snap.timestamp) or "unknown time"
            local plan = FindDataFromArchive(i)
            local detail
            if not plan then
                detail = "|cff888888nothing missing|r"
            else
                local bits = {}
                if plan.recreateCount > 0 then
                    table.insert(bits, string.format("|cffff8844%d missing chars|r", plan.recreateCount))
                end
                if plan.fillCount > 0 then
                    table.insert(bits, string.format("|cffffd100%d with gaps|r", plan.fillCount))
                end
                detail = table.concat(bits, ", ")
            end
            print(string.format("  |cff00ff00%d|r  %s  —  %d chars saved  —  %s  (%s)",
                i, when, snap.chars or 0, detail, snap.reason or "snapshot"))
        end
        print("  Use |cff00ff00/pvphub restore <number>|r to restore one.")
        return
    elseif command == "restore" then
        -- Restore missing season data from an archived snapshot. Never
        -- overwrites anything present — see FindDataFromArchive.
        local index = tonumber(args[2]) or 1
        local archive = PVPHUB_DB_ARCHIVE
        if type(archive) ~= "table" or not archive[index] then
            PVPHubPrint("|cffff0000[PVPHUB]|r No backup #" .. index .. ". Use |cff00ff00/pvphub backups|r to see what's available.")
            return
        end
        local snapshot = archive[index]
        local plan = FindDataFromArchive(index)
        if not plan then
            PVPHubPrint("|cffff0000[PVPHUB]|r Nothing to restore from backup #" .. index .. " — your current data already has everything it holds.")
            return
        end
        local whenText = snapshot.timestamp and date("%d.%m.%Y %H:%M", snapshot.timestamp) or "an earlier time"
        local what = {}
        if plan.recreateCount > 0 then
            table.insert(what, string.format("bring back %d character(s) that are missing entirely", plan.recreateCount))
        end
        if plan.fillCount > 0 then
            table.insert(what, string.format("fill in missing season data (ratings, win/loss, match history) for %d character(s)", plan.fillCount))
        end
        PVPHUB._pendingWipeRestorePlan = plan
        PVPHUB.ShowDialog("PVPHUB_RESTORE_LAST_WIPE", string.format(
            "Restore from the backup taken %s (%s)?\n\nThis will %s.\n\nNothing you currently have is overwritten.",
            whenText, snapshot.reason or "snapshot", table.concat(what, ", and ")))
        return
    elseif command == "resetpos" then
        -- Reset window positions to center of screen
        PVPHUB_SETTINGS.compactWindowPos = nil
        PVPHUB_SETTINGS.windowPos = nil
        PVPHubPrint("|cffff0000[PVPHUB]|r Window positions reset! Close and reopen windows to see them centered.")
        -- If compact window is open, reposition it immediately
        if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
            PVPHUB.compactWindow:ClearAllPoints()
            PVPHUB.compactWindow:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        end
        -- If main window is open, reposition it immediately
        if PVPHUB.window and PVPHUB.window:IsShown() then
            PVPHUB.window:ClearAllPoints()
            PVPHUB.window:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        end
        return
    elseif command == "seasonlabel" then
        -- Relabel the currently-active season in the Stats tab, e.g.
        -- "/pvphub seasonlabel Midnight Season 2". Only affects display —
        -- the underlying season-scoped filtering is unaffected.
        local rawSeason = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
        if rawSeason <= 0 then
            PVPHubPrint("|cffff0000[PVPHUB]|r Could not determine the current season from the API.")
            return
        end
        PVPHUB_SETTINGS.seasonLabels = PVPHUB_SETTINGS.seasonLabels or {}
        local label = #args > 1 and table.concat(args, " ", 2) or nil
        if not label or label == "" then
            PVPHUB_SETTINGS.seasonLabels[rawSeason] = nil
            PVPHubPrint("|cffff0000[PVPHUB]|r Season label cleared — the Season tab will show \"Season " .. rawSeason .. "\".")
        else
            PVPHUB_SETTINGS.seasonLabels[rawSeason] = label
            PVPHubPrint("|cffff0000[PVPHUB]|r Season tab will now show \"" .. label .. "\" for the current season.")
        end
        if PVPHUB.window and PVPHUB.window.statsFrame and PVPHUB.window.RenderStatsFor and PVPHUB.window.currentTab == "stats" then
            PVPHUB.window.RenderStatsFor()
        end
        return
    elseif command == "help" then
        print("|cffff0000[PVPHUB]|r Available commands:")
        print("  |cff00ff00/pvphub|r - Toggle main window")
        print("  |cff00ff00/ph|r - Shorthand for /pvphub")
        print("  |cff00ff00/pvphub compact|r - Toggle compact window")
        print("  |cff00ff00/pvphub toggle|r - Same as /pvphub (for keybind testing)")
        print("  |cff00ff00/pvphub help|r - Show this help")
        print("  |cff00ff00/pvphub fix|r - Restore window size")
        print("  |cff00ff00/pvphub welcome|r - Show the first-install welcome window")
        print("  |cff00ff00/pvphub resetpos|r - Reset window positions to center")
        print("  |cff00ff00/pvphub resethonor|r - Reset honor warnings")
        print("  |cff00ff00/pvphub resetseason|r - Reset season data")
        print("  |cff00ff00/pvphub backup|r - Create a data backup right now")
        print("  |cff00ff00/pvphub backups|r - List saved data backups")
        print("  |cff00ff00/pvphub restore <n>|r - Restore missing season data from backup <n>")
        print("  |cff00ff00/pvphub seasonlabel <name>|r - Rename the current season shown in the Season tab (no name clears it)")
        print("")
        print("|cffff0000[PVPHUB]|r You can also set a custom keybind in:")
        print("  |cffffff00ESC > Options > Keybindings > PVP HUB > Toggle PVP HUB Window|r")
        return
    elseif command == "toggle" then
        -- Explicit toggle command for testing keybinds
        if PVPHUB.window and PVPHUB.window:IsShown() then
            PVPHUB.window:Hide()
        else
            -- Use the main window showing logic below
            command = ""
        end
        if command == "toggle" then return end
    elseif command == "cleartest" then
        local testKeys = {
            "Pikaboo-Stormrage", "Whaazz-Kazzak", "Venruki-Silvermoon",
            "Cdew-Illidan", "Lolflay-Outland", "Stoopzz-Sargeras",
            "Mes-Ravencrest", "Regentlord-Draenor", "Reck-Area52",
            "Kollektiv-TarrenMill", "Hotted-TarrenMill", "Zugzug-Dunemaul",
        }
        for _, k in ipairs(testKeys) do PVPHUB_DB[k] = nil end
        PVPHUB_RefreshUI()
        PVPHubPrint("|cff00ff00[PVPHUB]|r Test data removed.")
        return
    elseif command == "test" then
        -- Inject dummy characters to test every UI feature.
        -- CR (Current Rating) goes in rating fields; bracketStats gates the rating display.
        -- MMR goes in mmrHistory (the authoritative source read by tooltips).
        -- mmrHistory entry fields: postMatchMMR, preMatchMMR, mmrChange, specID, timestamp.
        -- Honor cap ~15000, Conquest cap ~1800, BloodyTokens cap ~3000.
        local ts = GetServerTime()
        local function mh(specID, cr, mmr)
            return { specID=specID, postMatchMMR=mmr, preMatchMMR=mmr-25, mmrChange=25,
                     rating=cr, ratingChange=12, timestamp=ts }
        end
        -- Flat bracketStats entry (2v2, 3v3, RBG)
        local function bs(rating, won, lost)
            return { rating=rating, won=won, lost=lost, played=won+lost, seasonBest=rating+50 }
        end
        -- Per-spec bracketStats entry (Shuffle, Blitz — keyed by specID inside the bracket table)
        local function bss(rating, won, lost)
            return { rating=rating, won=won, lost=lost, played=won+lost, seasonBest=rating+30 }
        end

        -- 1: Pikaboo-Stormrage – Rogue, ~3100 orange (Glad)
        PVPHUB_DB["Pikaboo-Stormrage"] = {
            class="ROGUE", specID=261, lastActiveSpecID=261, displayName="Pikaboo",
            honor=15000, conquest=1800, bloodstones=25, bloodytokens=3000,
            conquestWeeklyData     = { seasonMaximum=1800, cappedThisWeek=true },
            bloodytokensWeeklyData = { seasonMaximum=3000, cappedThisWeek=true },
            rating2v2=3050, rating3v3=3080, ratingRBG=2980,
            ratingShuffle = { [261]=3124, [259]=3010 },
            ratingBlitz   = { [261]=3060 },
            bracketStats = {
                rating2v2     = bs(3050, 124, 68),
                rating3v3     = bs(3080, 130, 71),
                ratingRBG     = bs(2980, 110, 62),
                ratingShuffle = { [261]=bss(3124, 210, 118), [259]=bss(3010, 198, 112) },
                ratingBlitz   = { [261]=bss(3060, 145, 82) },
            },
            mmrHistory = {
                rating2v2     = { mh(261, 3050, 3120) },
                rating3v3     = { mh(261, 3080, 3150) },
                ratingRBG     = { mh(261, 2980, 3050) },
                ratingShuffle = { mh(259, 3010, 3080), mh(261, 3124, 3190) },
                ratingBlitz   = { mh(261, 3060, 3130) },
            },
            -- Gladiator: early progress (red band, <25%)
            titleProgress = {
                gladiator = { achievementID=62930, bracketKey="rating3v3", current=6, required=50, completed=false, lastUpdated=ts },
            },
        }

        -- 2: Cdew-Illidan – Shaman, ~2800 orange
        PVPHUB_DB["Cdew-Illidan"] = {
            class="SHAMAN", specID=264, lastActiveSpecID=264, displayName="Cdew",
            honor=15000, conquest=1800, bloodstones=21, bloodytokens=2960,
            conquestWeeklyData     = { seasonMaximum=1800, cappedThisWeek=true },
            bloodytokensWeeklyData = { seasonMaximum=2960, cappedThisWeek=false },
            rating2v2=2780, rating3v3=2820, ratingRBG=2750,
            ratingShuffle = { [264]=2860, [262]=2720 },
            ratingBlitz   = { [264]=2800 },
            bracketStats = {
                rating2v2     = bs(2780, 98, 58),
                rating3v3     = bs(2820, 104, 61),
                ratingRBG     = bs(2750, 92, 55),
                ratingShuffle = { [264]=bss(2860, 178, 98), [262]=bss(2720, 155, 92) },
                ratingBlitz   = { [264]=bss(2800, 112, 65) },
            },
            mmrHistory = {
                rating2v2     = { mh(264, 2780, 2850) },
                rating3v3     = { mh(264, 2820, 2890) },
                ratingRBG     = { mh(264, 2750, 2820) },
                ratingShuffle = { mh(262, 2720, 2790), mh(264, 2860, 2930) },
                ratingBlitz   = { mh(264, 2800, 2870) },
            },
            -- Legend: earned (gold "Earned!" state, with a win date)
            titleProgress = {
                legend = { achievementID=62932, bracketKey="ratingShuffle", current=100, required=100, completed=true,
                           earnedMonth=5, earnedDay=29, earnedYear=26, lastUpdated=ts },
            },
        }

        -- 3: Whaazz-Kazzak – Paladin, ~2500 orange
        PVPHUB_DB["Whaazz-Kazzak"] = {
            class="PALADIN", specID=65, lastActiveSpecID=65, displayName="Whaazz",
            honor=15000, conquest=1800, bloodstones=22, bloodytokens=2900,
            conquestWeeklyData     = { seasonMaximum=1800, cappedThisWeek=true },
            bloodytokensWeeklyData = { seasonMaximum=2900, cappedThisWeek=false },
            rating2v2=2460, rating3v3=2510, ratingRBG=2480,
            ratingShuffle = { [65]=2540, [70]=2420 },
            ratingBlitz   = { [65]=2500 },
            bracketStats = {
                rating2v2     = bs(2460, 78, 50),
                rating3v3     = bs(2510, 84, 53),
                ratingRBG     = bs(2480, 80, 51),
                ratingShuffle = { [65]=bss(2540, 148, 88), [70]=bss(2420, 128, 82) },
                ratingBlitz   = { [65]=bss(2500, 92, 60) },
            },
            mmrHistory = {
                rating2v2     = { mh(65, 2460, 2530) },
                rating3v3     = { mh(65, 2510, 2580) },
                ratingRBG     = { mh(65, 2480, 2550) },
                ratingShuffle = { mh(70, 2420, 2490), mh(65, 2540, 2610) },
                ratingBlitz   = { mh(65, 2500, 2570) },
            },
            -- Strategist: near-complete (green band, >=75%)
            titleProgress = {
                strategist = { achievementID=62950, bracketKey="ratingBlitz", current=20, required=25, completed=false, lastUpdated=ts },
            },
        }

        -- 4: Stoopzz-Sargeras – Evoker, ~2350 orange (low end)
        PVPHUB_DB["Stoopzz-Sargeras"] = {
            class="EVOKER", specID=1468, lastActiveSpecID=1468, displayName="Stoopzz",
            honor=14200, conquest=1750, bloodstones=19, bloodytokens=2780,
            conquestWeeklyData     = { seasonMaximum=1750, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=2780, cappedThisWeek=false },
            rating2v2=2320, rating3v3=2380, ratingRBG=2340,
            ratingShuffle = { [1468]=2410, [1467]=2300 },
            ratingBlitz   = { [1468]=2350 },
            bracketStats = {
                rating2v2     = bs(2320, 68, 46),
                rating3v3     = bs(2380, 74, 49),
                ratingRBG     = bs(2340, 70, 47),
                ratingShuffle = { [1468]=bss(2410, 118, 76), [1467]=bss(2300, 105, 72) },
                ratingBlitz   = { [1468]=bss(2350, 82, 54) },
            },
            mmrHistory = {
                rating2v2     = { mh(1468, 2320, 2390) },
                rating3v3     = { mh(1468, 2380, 2450) },
                ratingRBG     = { mh(1468, 2340, 2410) },
                ratingShuffle = { mh(1467, 2300, 2370), mh(1468, 2410, 2480) },
                ratingBlitz   = { mh(1468, 2350, 2420) },
            },
        }

        -- 5: Venruki-Silvermoon – Mage, ~2200 purple
        PVPHUB_DB["Venruki-Silvermoon"] = {
            class="MAGE", specID=64, lastActiveSpecID=64, displayName="Venruki",
            honor=13800, conquest=1670, bloodstones=18, bloodytokens=2550,
            conquestWeeklyData     = { seasonMaximum=1670, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=2550, cappedThisWeek=false },
            rating2v2=2150, rating3v3=2210,
            ratingShuffle = { [64]=2240, [63]=2180 },
            ratingBlitz   = { [64]=2200, [63]=2160 },
            bracketStats = {
                rating2v2     = bs(2150, 58, 44),
                rating3v3     = bs(2210, 64, 47),
                ratingShuffle = { [64]=bss(2240, 105, 78), [63]=bss(2180, 98, 74) },
                ratingBlitz   = { [64]=bss(2200, 80, 60), [63]=bss(2160, 75, 58) },
            },
            mmrHistory = {
                rating2v2     = { mh(64, 2150, 2220) },
                rating3v3     = { mh(64, 2210, 2280) },
                ratingShuffle = { mh(63, 2180, 2250), mh(64, 2240, 2310) },
                ratingBlitz   = { mh(63, 2160, 2230), mh(64, 2200, 2270) },
            },
        }

        -- 6: Lolflay-Outland – Warlock, ~2100 purple (low end)
        PVPHUB_DB["Lolflay-Outland"] = {
            class="WARLOCK", specID=267, lastActiveSpecID=267, displayName="Lolflay",
            honor=11500, conquest=1380, bloodstones=15, bloodytokens=2150,
            conquestWeeklyData     = { seasonMaximum=1380, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=2150, cappedThisWeek=false },
            rating2v2=2080, rating3v3=2120,
            ratingShuffle = { [267]=2140, [265]=2100 },
            ratingBlitz   = { [267]=2110 },
            bracketStats = {
                rating2v2     = bs(2080, 52, 42),
                rating3v3     = bs(2120, 58, 45),
                ratingShuffle = { [267]=bss(2140, 95, 72), [265]=bss(2100, 88, 70) },
                ratingBlitz   = { [267]=bss(2110, 72, 56) },
            },
            mmrHistory = {
                rating2v2     = { mh(267, 2080, 2150) },
                rating3v3     = { mh(267, 2120, 2190) },
                ratingShuffle = { mh(265, 2100, 2170), mh(267, 2140, 2210) },
                ratingBlitz   = { mh(267, 2110, 2180) },
            },
        }

        -- 7: Mes-Ravencrest – Demon Hunter, ~2000 blue
        PVPHUB_DB["Mes-Ravencrest"] = {
            class="DEMONHUNTER", specID=577, lastActiveSpecID=577, displayName="Mes",
            honor=9200, conquest=1140, bloodstones=11, bloodytokens=1700,
            conquestWeeklyData     = { seasonMaximum=1140, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=1700, cappedThisWeek=false },
            rating2v2=1970, rating3v3=2010,
            ratingShuffle = { [577]=2030 },
            ratingBlitz   = { [577]=1990 },
            bracketStats = {
                rating2v2     = bs(1970, 46, 38),
                rating3v3     = bs(2010, 50, 40),
                ratingShuffle = { [577]=bss(2030, 82, 64) },
                ratingBlitz   = { [577]=bss(1990, 68, 55) },
            },
            mmrHistory = {
                rating2v2     = { mh(577, 1970, 2040) },
                rating3v3     = { mh(577, 2010, 2080) },
                ratingShuffle = { mh(577, 2030, 2100) },
                ratingBlitz   = { mh(577, 1990, 2060) },
            },
        }

        -- 8: Regentlord-Draenor – Death Knight, ~1950 blue (low end)
        PVPHUB_DB["Regentlord-Draenor"] = {
            class="DEATHKNIGHT", specID=252, lastActiveSpecID=252, displayName="Regentlord",
            honor=6800, conquest=740, bloodstones=7, bloodytokens=1050,
            conquestWeeklyData     = { seasonMaximum=740,  cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=1050, cappedThisWeek=false },
            rating2v2=1950, rating3v3=1970,
            ratingShuffle = { [252]=1960, [251]=1950 },
            ratingBlitz   = { [252]=1955 },
            bracketStats = {
                rating2v2     = bs(1950, 42, 36),
                rating3v3     = bs(1970, 44, 37),
                ratingShuffle = { [252]=bss(1960, 72, 58), [251]=bss(1950, 68, 56) },
                ratingBlitz   = { [252]=bss(1955, 50, 42) },
            },
            mmrHistory = {
                rating2v2     = { mh(252, 1950, 2020) },
                rating3v3     = { mh(252, 1970, 2040) },
                ratingShuffle = { mh(251, 1950, 2020), mh(252, 1960, 2030) },
                ratingBlitz   = { mh(252, 1955, 2025) },
            },
        }

        -- 9: Reck-Area52 – Monk, ~1880 green
        PVPHUB_DB["Reck-Area52"] = {
            class="MONK", specID=269, lastActiveSpecID=269, displayName="Reck",
            honor=5600, conquest=590, bloodstones=5, bloodytokens=870,
            conquestWeeklyData     = { seasonMaximum=590, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=870, cappedThisWeek=false },
            rating2v2=1860, rating3v3=1890,
            ratingShuffle = { [269]=1910, [270]=1870 },
            ratingBlitz   = { [269]=1880 },
            bracketStats = {
                rating2v2     = bs(1860, 38, 33),
                rating3v3     = bs(1890, 40, 35),
                ratingShuffle = { [269]=bss(1910, 62, 54), [270]=bss(1870, 56, 50) },
                ratingBlitz   = { [269]=bss(1880, 44, 38) },
            },
            mmrHistory = {
                rating2v2     = { mh(269, 1860, 1930) },
                rating3v3     = { mh(269, 1890, 1960) },
                ratingShuffle = { mh(270, 1870, 1940), mh(269, 1910, 1980) },
                ratingBlitz   = { mh(269, 1880, 1950) },
            },
        }

        -- 10: Kollektiv-TarrenMill – Priest, ~1820 green (low end)
        PVPHUB_DB["Kollektiv-TarrenMill"] = {
            class="PRIEST", specID=257, lastActiveSpecID=257, displayName="Kollektiv",
            honor=7100, conquest=820, bloodstones=7, bloodytokens=1200,
            conquestWeeklyData     = { seasonMaximum=820, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=1200, cappedThisWeek=false },
            rating2v2=1810, rating3v3=1830,
            ratingShuffle = { [257]=1840, [258]=1820 },
            ratingBlitz   = { [257]=1825 },
            bracketStats = {
                rating2v2     = bs(1810, 34, 30),
                rating3v3     = bs(1830, 36, 31),
                ratingShuffle = { [257]=bss(1840, 58, 50), [258]=bss(1820, 54, 48) },
                ratingBlitz   = { [257]=bss(1825, 40, 35) },
            },
            mmrHistory = {
                rating2v2     = { mh(257, 1810, 1880) },
                rating3v3     = { mh(257, 1830, 1900) },
                ratingShuffle = { mh(258, 1820, 1890), mh(257, 1840, 1910) },
                ratingBlitz   = { mh(257, 1825, 1895) },
            },
        }

        -- 11: Hotted-TarrenMill – Warrior, ~1650 white, note attached
        PVPHUB_DB["Hotted-TarrenMill"] = {
            class="WARRIOR", specID=71, lastActiveSpecID=71, displayName="Hotted",
            honor=3200, conquest=310, bloodstones=3, bloodytokens=420,
            conquestWeeklyData     = { seasonMaximum=310, cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=420, cappedThisWeek=false },
            rating2v2=1640, rating3v3=1660,
            ratingShuffle = { [71]=1670, [72]=1650 },
            ratingBlitz   = { [71]=1645 },
            note = "Climbing back up – taking it slow this season!",
            bracketStats = {
                rating2v2     = bs(1640, 26, 27),
                rating3v3     = bs(1660, 28, 26),
                ratingShuffle = { [71]=bss(1670, 44, 42), [72]=bss(1650, 40, 40) },
                ratingBlitz   = { [71]=bss(1645, 30, 29) },
            },
            mmrHistory = {
                rating2v2     = { mh(71, 1640, 1700) },
                rating3v3     = { mh(71, 1660, 1720) },
                ratingShuffle = { mh(72, 1650, 1710), mh(71, 1670, 1730) },
                ratingBlitz   = { mh(71, 1645, 1705) },
            },
        }

        -- 12: Zugzug-Dunemaul – Hunter, ~1300 white (fresh), note attached
        PVPHUB_DB["Zugzug-Dunemaul"] = {
            class="HUNTER", specID=253, lastActiveSpecID=253, displayName="Zugzug",
            honor=650, conquest=0, bloodstones=0, bloodytokens=80,
            conquestWeeklyData     = { seasonMaximum=0,  cappedThisWeek=false },
            bloodytokensWeeklyData = { seasonMaximum=80, cappedThisWeek=false },
            rating2v2=1280, rating3v3=0,
            ratingShuffle = { [253]=1320 },
            ratingBlitz   = {},
            note = "Fresh alt, just starting PvP – wish me luck :)",
            bracketStats = {
                rating2v2     = bs(1280, 8, 14),
                ratingShuffle = { [253]=bss(1320, 10, 16) },
            },
            mmrHistory = {
                rating2v2     = { mh(253, 1280, 1330) },
                ratingShuffle = { mh(253, 1320, 1370) },
            },
        }

        PVPHUB_RefreshUI()
        PVPHubPrint("|cff00ff00[PVPHUB]|r Test data injected (12 characters). Use |cffffd100/pvphub cleartest|r to remove them.")
        return
    end

    -- Check if player is in combat before opening window
    if InCombatLockdown() then
        -- If window is already open and visible, allow closing it
        if PVPHUB.window and PVPHUB.window:IsShown() then
            PVPHUB.window:Hide()
            return
        end
        -- If trying to open during combat, set pending flag and notify player
        PVPHUB._pendingWindowOpen = true
        PVPHubPrint("|cffff0000[PVPHUB]|r PVPHUB will load after dropping combat")
        return
    end

    if PVPHUB.window and PVPHUB.window:IsShown() then
        PVPHUB.window:Hide()
        return
    end

    -- If window exists but is hidden, show it instantly with cached content then refresh
    if PVPHUB.window then
        PVPHUB.window:Show()
        if PVPHUB.Themes then PVPHUB.Themes:UpdateWindow(PVPHUB.window) end
        if PVPHUB.window.StartFadeInAnimation then
            PVPHUB.window.StartFadeInAnimation()
        end
        UpdateAllData()
        return
    end

    -- First open: load data then create the window below
    UpdateAllData()

    if not PVPHUB.window then
        -- Create window frame
        local f = CreateFrame("Frame", "PVPHUBWindow", UIParent)

        -- Border ring (7 units larger on all sides, drawn behind the
        -- background). Its corners are concentric with the background's, so
        -- the ring is equally wide all the way round.
        f.borderTex = PVPHUB.CreateRoundedShape(f, "BACKGROUND", -2, 7, PVPHUB.WINDOW_CORNER_RADIUS + 7)

        -- Background
        f.bgTex = PVPHUB.CreateRoundedShape(f, "BACKGROUND", -1, 0, PVPHUB.WINDOW_CORNER_RADIUS)

        -- "Rounded Frame" setting: rounds or squares the background, the
        -- border ring and the glow layers together.
        function f:ApplyFrameStyle()
            local rounded = PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.roundedFrame
            if rounded == nil then rounded = true end
            self.bgTex:SetRounded(rounded)
            self.borderTex:SetRounded(rounded)
            for _, layer in ipairs(self.glowLayers or {}) do
                layer:SetRounded(rounded)
            end
            if self.tabRail then self.tabRail:Paint() end   -- the tabs' place
        end

        -- Ensure theme is applied to match current theme colors
        ApplyTheme()
        f:ApplyFrameStyle()

        -- Initialize window opacity setting
        PVPHUB_SETTINGS.windowOpacity = PVPHUB_SETTINGS.windowOpacity or 0.95

        local bgColor = UI_CONSTANTS.COLORS.WINDOW_BG
        local opacity = PVPHUB_SETTINGS.windowOpacity or 0.95
        ApplyWindowBGColor(f, bgColor[4] * opacity)
        local b = UI_CONSTANTS.COLORS.WINDOW_BORDER
        f.borderTex:SetVertexColor(b[1], b[2], b[3], (b[4] or 1) * 0.3)

        f:SetFrameStrata("HIGH")
        
        -- Calculate optimal window size based on screen resolution
        local optimalWidth, optimalHeight = CalculateOptimalWindowSize()
        
        -- Set initial size (height from saved settings, width calculated dynamically from columns)
        if PVPHUB_SETTINGS.windowSize then
            local savedHeight = PVPHUB_SETTINGS.windowSize.height
            local screenHeight = UIParent:GetHeight()
            
            -- Always use optimal width calculated from columns, ignore saved width
            f:SetWidth(optimalWidth)
            
            -- Use saved height if available and within bounds
            if savedHeight then
                local maxAllowedHeight = screenHeight * 0.85
                f:SetHeight(math.min(savedHeight, maxAllowedHeight))
            else
                f:SetHeight(optimalHeight)
            end
        else
            f:SetWidth(optimalWidth)
            f:SetHeight(optimalHeight)
        end
        f:SetPoint("CENTER")
        
        -- Add smooth fade-in animation for backdrop only (not affecting child elements)
        -- This function will be called every time the window is shown
        local function StartFadeInAnimation()
            local bgColor = UI_CONSTANTS.COLORS.WINDOW_BG
            ApplyWindowBGColor(f, 0)

            local animationTimer = 0
            local animationDuration = 0.3
            local startAlpha = 0
            local targetAlpha = PVPHUB_SETTINGS.windowOpacity or bgColor[4] or 0.95

            if not f.fadeInFrame then
                f.fadeInFrame = CreateFrame("Frame")
            end

            f.fadeInFrame:SetScript("OnUpdate", function(self, elapsed)
                animationTimer = animationTimer + elapsed
                local progress = math.min(animationTimer / animationDuration, 1)
                progress = 1 - (1 - progress)^3
                local currentAlpha = startAlpha + (targetAlpha - startAlpha) * progress
                ApplyWindowBGColor(f, currentAlpha)
                if progress >= 1 then
                    self:SetScript("OnUpdate", nil)
                    ApplyWindowBGColor(f, targetAlpha)
                end
            end)

            C_Timer.After(animationDuration + 0.1, function()
                if f and f.bgTex then
                    ApplyWindowBGColor(f, PVPHUB_SETTINGS.windowOpacity)
                end
            end)
        end
        
        -- Store the animation function for reuse
        f.StartFadeInAnimation = StartFadeInAnimation
        
        -- Hide the window initially to prevent flicker
        f:Hide()
        
        -- Start the initial fade-in animation after a brief delay
        C_Timer.After(0.05, function()
            if f and f.StartFadeInAnimation then
                f:Show() -- Show the window right before starting animation
                f.StartFadeInAnimation()
            end
        end)
        
        -- Multi-layer soft glow: each layer sits further behind and more
        -- transparent; their corners are concentric with the window's.
        local glowLayers = {}
        local glowOffsets = { {2, 0.25}, {4, 0.14}, {7, 0.07}, {10, 0.03} }
        local gc = UI_CONSTANTS.COLORS.WINDOW_GLOW
        local baseOpacity = PVPHUB_SETTINGS.windowOpacity or 0.95
        for i, cfg in ipairs(glowOffsets) do
            local off, alpha = cfg[1], cfg[2]
            local layer = CreateFrame("Frame", nil, f)
            layer:SetPoint("TOPLEFT",     f, "TOPLEFT",     -off,  off)
            layer:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT",  off, -off)
            layer:SetFrameLevel(f:GetFrameLevel() - 1)
            local tex = PVPHUB.CreateRoundedShape(layer, "BACKGROUND", -i, 0, PVPHUB.WINDOW_CORNER_RADIUS + off)
            tex:SetVertexColor(gc[1], gc[2], gc[3], alpha * baseOpacity)
            glowLayers[i] = tex
        end
        f.glowFrame  = glowLayers[1] -- kept for compat
        f.glowLayers = glowLayers
        f:ApplyFrameStyle() -- round the glow layers too
        ApplyWindowGlowVisibility(f)

        -- Blizzard close button, desaturated + recolored to silver
        local closeButton = CreateFrame("Button", nil, f, "UIPanelCloseButton")
        closeButton:SetSize(26, 26)
        -- y=-14 to align with dropdown menus
        closeButton:SetPoint("TOPRIGHT", f, "TOPRIGHT", -18, -14)
        closeButton:SetFrameLevel(f:GetFrameLevel() + 5)
        -- Desaturate to strip baked-in red, then apply silver
        local _nt = closeButton:GetNormalTexture()
        local _pt = closeButton:GetPushedTexture()
        local _ht = closeButton:GetHighlightTexture()
        _nt:SetDesaturated(true)
        _pt:SetDesaturated(true)
        _ht:SetDesaturated(true)
        _nt:SetVertexColor(0.82, 0.82, 0.88, 1)
        _pt:SetVertexColor(0.55, 0.55, 0.60, 1)
        _ht:SetVertexColor(1, 1, 1, 1)
        closeButton.normalTex    = _nt
        closeButton.pushedTex    = _pt
        closeButton.highlightTex = _ht
        closeButton:SetScript("OnClick", function() f:Hide() end)
        f.closeButton = closeButton
        -- 7.0: the UI kit replaces the silver art with its thin "×"
        if PVPHUB.UI then PVPHUB.UI.SkinCloseButton(closeButton) end

        -- Force-close the interactive Honor/Conquest/Gold totals popup
        -- whenever the main window closes, however it closes (close button,
        -- Escape, /pvphub toggle, etc.) — it's a separate top-level frame
        -- parented to UIParent, not a child of f, so hiding f alone doesn't
        -- take it down with it.
        f:HookScript("OnHide", function()
            if _totalsPopup then _totalsPopup:Hide() end
            -- A column or group drag the window closes in the middle of
            -- (Escape, /pvphub) drops nothing, and its copy doesn't come back
            -- with the window; the next opening redraws the faded header
            if PVPHUB._draggingColumnKey or PVPHUB._draggingGroupIndex then
                PVPHUB._draggingColumnKey, PVPHUB._draggingGroupIndex = nil, nil
                if PVPHUB._columnDragGhost then PVPHUB._columnDragGhost:End() end
                if PVPHUB._groupDragGhost then PVPHUB._groupDragGhost:End() end
                PVPHUB._mainRenderSig = nil
            end
        end)

        -- Create scroll frame with modern TWW styling
        local scrollFrame = CreateFrame("ScrollFrame", "PVPHUBScrollFrame", f, "ScrollFrameTemplate")
        PVPHUB.EnableSmoothScroll(scrollFrame, 40)
        scrollFrame:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -90) -- Below the headers at -62 (~28px tall); the title row has the toolbar, the tabs are a rail outside
        scrollFrame:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -45, 60) -- Reduced bottom margin from 85 to 60 to close gap
        
        -- Apply modern TWW scrollbar styling immediately after creation.
        -- Anchored relative to the window frame itself (not this scrollFrame)
        -- so its position/length exactly matches the Settings and Season
        -- tabs' bars, which use the same PVPHUB_SCROLLBAR_NUDGE.
        ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS, PVPHUB_SCROLLBAR_NUDGE(f))

        -- Create content frame inside scroll frame
        local contentFrame = CreateFrame("Frame", "PVPHUBContentFrame", scrollFrame)
        contentFrame:SetSize(UI_CONSTANTS.CONTENT_WIDTH, 1)
        scrollFrame:SetScrollChild(contentFrame)

        f.scrollFrame = scrollFrame
        f.contentFrame = contentFrame

        -- Initialize variables
        -- Use saved sortKey from settings, default to "highestRating"
        PVPHUB_SETTINGS.sortKey = PVPHUB_SETTINGS.sortKey or "highestRating"
        PVPHUB.sortKey = PVPHUB_SETTINGS.sortKey
        -- Use saved window scale or default to 1.0
        PVPHUB_SETTINGS.windowScale = PVPHUB_SETTINGS.windowScale or 1.0
        f.currentScale = PVPHUB_SETTINGS.windowScale
        f.scaleButtons = {}
        f.headers = {}
        f.rows = {}
        f.rowBackgrounds = {}

        -- Window is now fixed size - no resizing functionality
        f:SetResizable(false)
        
        -- Function to restore window to proper size if it gets corrupted
        f.RestoreSize = function(self)
            local width = PVPHUB_SETTINGS.windowSize and PVPHUB_SETTINGS.windowSize.width or UI_CONSTANTS.WINDOW_WIDTH
            local height = PVPHUB_SETTINGS.windowSize and PVPHUB_SETTINGS.windowSize.height or UI_CONSTANTS.WINDOW_HEIGHT
            -- Ensure both dimensions are within bounds
            width = math.max(600, math.min(1600, width))
            height = math.max(400, math.min(1200, height))  -- Minimum matches settings baseline
            self:SetSize(width, height)
            if self.UpdateContent then self:UpdateContent() end
            if self.UpdateGreetingLayout then self:UpdateGreetingLayout() end
        end
        
        f:SetMovable(true)
        f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetClampedToScreen(true)
        f:SetScript("OnDragStart", function(self)
            self:StartMoving()
        end)
        -- Saves where the window is by its top-left corner, so it opens there
        -- again whatever size it has then (its width follows the columns,
        -- and a centre-based position moved the corner when that changed).
        -- Saved after a drag, whenever it closes (X, Escape, /pvphub) and at
        -- logout or reload while it's open.
        function f:SaveWindowPos()
            local left, top = self:GetLeft(), self:GetTop()
            if not (left and top) then return end
            PVPHUB_SETTINGS.windowPos = { point = "TOPLEFT", relativePoint = "BOTTOMLEFT", x = left, y = top }
        end
        f:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            self:SaveWindowPos()
        end)
        -- Restore position if saved
        if PVPHUB_SETTINGS.windowPos then
            local pos = PVPHUB_SETTINGS.windowPos
            f:ClearAllPoints()
            f:SetPoint(pos.point or "CENTER", UIParent, pos.relativePoint or "CENTER", pos.x or 0, pos.y or 0)
        end

        -- Modern title with gradient effect
        -- Deliberately NOT RegisterTrackedFont'd — this is the addon's own
        -- brand mark, so it's hardcoded to the bundled Prototype font and
        -- stays put regardless of the user's Style > Font selection.
        f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        f.title:SetPoint("TOPLEFT", f, "TOPLEFT", 45, -15) -- Moved right to make room for logo
        f.title:SetText("PVP HUB")
        SafeSetFont(f.title, "Interface\\AddOns\\PVPHUB\\media\\fonts\\Prototype.ttf", 22, "OUTLINE")
        f.title:SetTextColor(unpack(UI_CONSTANTS.COLORS.TITLE_COLOR))
        
        -- PVPHUB logo next to title
        f.logo = f:CreateTexture(nil, "OVERLAY")
        f.logo:SetTexture("Interface\\AddOns\\PVPHUB\\media\\PVPHUB.png")
        f.logo:SetSize(24, 24) -- Adjust size to match title height
        f.logo:SetPoint("TOPLEFT", f, "TOPLEFT", 15, -12) -- Positioned just to the left of title
        
        -- Initialize current tab (always default to "characters" when opening PVPHUB)
        f.currentTab = "characters"
        
        -- The tabs (built below, after SwitchTab). f.tabs[id].button is the
        -- tab's button, which the minimap menu's "Open Settings" clicks.
        f.tabs = {}
        local tabData = {
            { key = "characters", text = "Characters", tip = "Character PvP Data",
              icon = "Interface\\Icons\\INV_Scroll_11" },
            { key = "stats", text = "Season", tip = "Season PvP Statistics",
              icon = "Interface\\Icons\\INV_Misc_Book_09" },
            { key = "settings", text = "Settings", tip = "Addon Settings & Configuration",
              icon = "Interface\\Icons\\trade_engineering" },
        }

        -- Short fade-in for the tab that was just switched to, instead of a
        -- hard cut. One shared driver frame fades everything passed in, so
        -- the freshly built header widgets don't each need a frame of their own.
        local TAB_FADE_DURATION = 0.18
        local tabFadeDriver = CreateFrame("Frame", nil, f)
        local tabFadeTargets = {}
        local function FadeInTab(objects)
            wipe(tabFadeTargets)
            for _, obj in ipairs(objects) do
                if obj and obj.SetAlpha then
                    obj:SetAlpha(0)
                    table.insert(tabFadeTargets, obj)
                end
            end
            local elapsedTotal = 0
            tabFadeDriver:SetScript("OnUpdate", function(self, elapsed)
                elapsedTotal = elapsedTotal + elapsed
                local t = math.min(1, elapsedTotal / TAB_FADE_DURATION)
                local alpha = t * t * (3 - 2 * t) -- ease in and out
                for _, obj in ipairs(tabFadeTargets) do obj:SetAlpha(alpha) end
                if t >= 1 then self:SetScript("OnUpdate", nil) end
            end)
        end

        -- Function to switch tabs (defined before tab creation)
        local function SwitchTab(tabId)
            f.currentTab = tabId
            -- Don't save tab state - always default to "characters" on reopen
            -- PVPHUB_SETTINGS.currentTab = tabId  -- Removed to prevent saving tab state

            -- Show/hide content based on active tab
            if tabId == "characters" then
                -- Show characters content
                if f.scrollFrame then f.scrollFrame:Show() end
                if f.greeting then
                    if PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage then
                        f.greeting:Hide()
                        if f.titleLine then f.titleLine:Hide() end
                    else
                        f.greeting:Show()
                    end
                end
                if f.titleLine then
                    if PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage then
                        f.titleLine:Hide()
                    else
                        f.titleLine:Show()
                    end
                end
                -- Show/hide manage groups button based on grouping enabled state
                if f.manageGroupsBtn then
                    if PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled then
                        f.manageGroupsBtn:Show()
                    else
                        f.manageGroupsBtn:Hide()
                    end
                end
                
                -- Hide settings/stats content
                if f.settingsFrame then f.settingsFrame:Hide() end
                if f.statsFrame then f.statsFrame:Hide() end
                if f.UpdateContent then f:UpdateContent() end
                -- Headers use PVPHUBDataFont template — no SetFont override needed.

                -- Sort/Show-Hide only apply to the character list, so they're
                -- hidden on the other tabs (see below) and restored here.
                if _G["PVPHUBSortDropdown"]   then _G["PVPHUBSortDropdown"]:Show()   end
                -- Show/Hide only switches the list's columns: not in the card view
                if _G["PVPHUBColumnDropdown"] then
                    _G["PVPHUBColumnDropdown"]:SetShown(not (PVPHUB.Cards and PVPHUB.Cards.IsActive()))
                end
                if f.viewToggle then f.viewToggle:Show() end

                -- Fade the list and its (just rebuilt) headers in together
                local fadeObjects = { f.scrollFrame }
                for _, header in ipairs(f.headers or {}) do
                    table.insert(fadeObjects, header)
                end
                if f.cardDetail then table.insert(fadeObjects, f.cardDetail) end
                FadeInTab(fadeObjects)
            elseif tabId == "stats" then
                -- Hide characters content
                if f.scrollFrame then f.scrollFrame:Hide() end
                if f.greeting then f.greeting:Hide() end
                if f.titleLine then f.titleLine:Hide() end
                if f.manageGroupsBtn then f.manageGroupsBtn:Hide() end
                if f.headers then
                    for _, header in ipairs(f.headers) do
                        if header then header:Hide() end
                    end
                end
                -- Extra safety sweep: hides ANY widget tagged _pvpHeaderWidget
                -- (set on every header/underline/hover-highlight/hoverBtn in
                -- UpdateContent), regardless of whether it's correctly
                -- present in f.headers — a defensive net against a header
                -- widget from a stale render lingering visible across tabs.
                for _, region in ipairs({ f:GetRegions() }) do
                    if region._pvpHeaderWidget then region:Hide() end
                end
                for _, child in ipairs({ f:GetChildren() }) do
                    if child._pvpHeaderWidget then child:Hide() end
                end
                -- Also clear any in-flight column drag state/ghost — leaving
                -- the tab mid-drag shouldn't leave a floating ghost tile
                -- behind on other tabs.
                PVPHUB._draggingColumnKey = nil
                if PVPHUB._columnDragGhost then PVPHUB._columnDragGhost:End() end
                PVPHUB._draggingGroupIndex = nil
                if PVPHUB._groupDragGhost then PVPHUB._groupDragGhost:End() end
                -- Sort/Show-Hide control the character list, which isn't
                -- shown on the Season tab — hide them so they don't sit there
                -- doing nothing.
                if _G["PVPHUBSortDropdown"]   then _G["PVPHUBSortDropdown"]:Hide()   end
                if _G["PVPHUBColumnDropdown"] then _G["PVPHUBColumnDropdown"]:Hide() end
                if f.viewToggle then f.viewToggle:Hide() end
                if f.cardDetail then f.cardDetail:Hide() end
                -- Hide settings content
                if f.settingsFrame then f.settingsFrame:Hide() end

                -- Show stats content, building it lazily on first visit
                if not f.statsFrame then
                    f:CreateStatsFrame()
                end
                if f.statsFrame then
                    f.statsFrame:Show()
                    -- Re-render on every visit so ratings that changed while the
                    -- tab was closed (a match finished, an alt logged in) show up.
                    if f.RenderStatsFor then
                        f.RenderStatsFor()
                    end
                    FadeInTab({ f.statsFrame })
                end
            elseif tabId == "settings" then
                -- Hide characters content
                if f.scrollFrame then f.scrollFrame:Hide() end
                if f.greeting then f.greeting:Hide() end
                if f.titleLine then f.titleLine:Hide() end
                if f.manageGroupsBtn then f.manageGroupsBtn:Hide() end
                -- Hide headers for settings view
                if f.headers then
                    for _, header in ipairs(f.headers) do
                        if header then header:Hide() end
                    end
                end
                -- Same defensive sweep + drag-state reset as the Season tab
                -- branch above.
                for _, region in ipairs({ f:GetRegions() }) do
                    if region._pvpHeaderWidget then region:Hide() end
                end
                for _, child in ipairs({ f:GetChildren() }) do
                    if child._pvpHeaderWidget then child:Hide() end
                end
                PVPHUB._draggingColumnKey = nil
                if PVPHUB._columnDragGhost then PVPHUB._columnDragGhost:End() end
                PVPHUB._draggingGroupIndex = nil
                if PVPHUB._groupDragGhost then PVPHUB._groupDragGhost:End() end
                -- Same as the Season tab — nothing here for Sort/Show-Hide to
                -- act on, so keep them out of the way.
                if _G["PVPHUBSortDropdown"]   then _G["PVPHUBSortDropdown"]:Hide()   end
                if _G["PVPHUBColumnDropdown"] then _G["PVPHUBColumnDropdown"]:Hide() end
                if f.viewToggle then f.viewToggle:Hide() end
                if f.cardDetail then f.cardDetail:Hide() end
                -- Hide stats content
                if f.statsFrame then f.statsFrame:Hide() end
                -- Show settings content
                if not f.settingsFrame then
                    f:CreateSettingsFrame()
                end
                if f.settingsFrame then
                    f.settingsFrame:Show()
                    FadeInTab({ f.settingsFrame })
                end

                -- Maintain consistent window height when switching tabs
                -- Do not resize window when switching to settings tab for seamless transition
            end
            
            -- Apply theme colors to tabs after switching to update active state
            if f.ApplyTabThemeColors then
                f.ApplyTabThemeColors()
            end
        end

        -- The tabs: Blizzard's tab art as before, turned on its side and
        -- stacked on the outside of the window's right edge, just below the
        -- rounded top corner (modules/ui_kit.lua), so the title row has room
        -- for the Characters tab's toolbar. The screen clamp counts the tabs
        -- as part of the window.
        local nav = PVPHUB.UI.CreateRail(f, tabData, SwitchTab, PVPHUB.WINDOW_CORNER_RADIUS + 8)
        f.tabRail = nav   -- not "nav": small windows use that for their sidebars
        f:SetClampRectInsets(0, nav:GetWidth(), 0, 0)
        for _, data in ipairs(tabData) do
            f.tabs[data.key] = { id = data.key, button = nav.byKey[data.key] }
        end

        -- Marks the active tab and takes the theme's color and opacity.
        -- Kept under its old name for its callers (SwitchTab, both theme
        -- dropdowns, both transparency sliders).
        f.ApplyTabThemeColors = function()
            nav:Paint()
            nav:Select(f.currentTab)
        end
        
        -- Function to create settings frame (will be called when settings tab is first accessed)
        function f:CreateSettingsFrame()
            -- Create container frame for settings tab
            local settingsContainer = CreateFrame("Frame", nil, f)
            settingsContainer:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -65)
            settingsContainer:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -45, 85)

            -- The entire build is wrapped in pcall and f.settingsFrame is only assigned
            -- on success. If a Lua error occurs anywhere below (bad saved variable,
            -- missing template, nil table field, etc.), the container is torn down and
            -- f.settingsFrame stays nil — so the next tab click retries the build instead
            -- of permanently caching a half-built/empty settings panel.
            local buildOk, buildErr = pcall(function()

            -- Create scroll frame with modern TWW styling
            local scrollFrame = CreateFrame("ScrollFrame", nil, settingsContainer, "ScrollFrameTemplate")
            scrollFrame:SetPoint("TOPLEFT", settingsContainer, "TOPLEFT", 0, 0)
            scrollFrame:SetPoint("BOTTOMRIGHT", settingsContainer, "BOTTOMRIGHT", -10, 0)
            ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS, PVPHUB_SCROLLBAR_NUDGE(f))
            PVPHUB.EnableSmoothScroll(scrollFrame, 40)

            -- Create scroll child
            local settingsFrame = CreateFrame("Frame", nil, scrollFrame)
            settingsFrame:SetSize(750, 800)
            scrollFrame:SetScrollChild(settingsFrame)
            scrollFrame:SetScript("OnSizeChanged", function(self, w, _)
                settingsFrame:SetWidth(w)
            end)
            f.settingsScrollFrame = scrollFrame

            -- ============================================================
            -- COLLAPSIBLE SECTION SYSTEM
            -- ============================================================

            -- Persist expand/collapse state per section
            if not PVPHUB_SETTINGS.settingsSections then
                PVPHUB_SETTINGS.settingsSections = {}
            end
            local ss = PVPHUB_SETTINGS.settingsSections
            if ss.display       == nil then ss.display       = false end
            if ss.notifications == nil then ss.notifications = false end
            if ss.queueTimer    == nil then ss.queueTimer    = false end
            if ss.appearance    == nil then ss.appearance    = false end
            if ss.advanced      == nil then ss.advanced      = false end

            local allSections   = {}
            local RecalcPositions  -- forward declaration

            -- Helper: build a collapsible section header + content frame
            local function MakeSection(key, title, colorRGB, iconPath)
                local expanded = (ss[key] ~= false)

                -- Header button with gradient fill that fades to the right
                local header = CreateFrame("Button", nil, settingsFrame, "BackdropTemplate")
                header:SetHeight(28)
                -- Minimal backdrop: transparent bg, keep a subtle bottom border line only
                header:SetBackdrop({
                    bgFile   = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, tileSize = 16, edgeSize = 8,
                    insets = {left=2, right=2, top=2, bottom=2},
                })
                header:SetBackdropColor(0, 0, 0, 0)
                header:SetBackdropBorderColor(colorRGB[1]*0.40, colorRGB[2]*0.40, colorRGB[3]*0.40, 0.35)

                -- Gradient texture: full color on left, transparent on right
                local gradTex = header:CreateTexture(nil, "BACKGROUND")
                gradTex:SetAllPoints(header)
                gradTex:SetTexture("Interface\\Buttons\\WHITE8x8")
                gradTex:SetGradient("HORIZONTAL",
                    CreateColor(colorRGB[1]*0.55, colorRGB[2]*0.55, colorRGB[3]*0.55, 0.92),
                    CreateColor(colorRGB[1]*0.15, colorRGB[2]*0.15, colorRGB[3]*0.15, 0.60))

                header:SetScript("OnEnter", function(self)
                    gradTex:SetGradient("HORIZONTAL",
                        CreateColor(colorRGB[1]*0.75, colorRGB[2]*0.75, colorRGB[3]*0.75, 0.97),
                        CreateColor(colorRGB[1]*0.25, colorRGB[2]*0.25, colorRGB[3]*0.25, 0.70))
                end)
                header:SetScript("OnLeave", function(self)
                    gradTex:SetGradient("HORIZONTAL",
                        CreateColor(colorRGB[1]*0.55, colorRGB[2]*0.55, colorRGB[3]*0.55, 0.92),
                        CreateColor(colorRGB[1]*0.15, colorRGB[2]*0.15, colorRGB[3]*0.15, 0.60))
                end)

                -- Icon
                local iconTex = header:CreateTexture(nil, "OVERLAY")
                iconTex:SetSize(18, 18)
                iconTex:SetPoint("LEFT", header, "LEFT", 8, 0)
                if iconPath then
                    iconTex:SetTexture(iconPath)
                    iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92) -- trim icon border
                    iconTex:SetVertexColor(1, 1, 1, 0.85)
                else
                    iconTex:SetAlpha(0)
                end

                local titleText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                titleText:SetPoint("LEFT", iconTex, "RIGHT", 7, 0)
                RegisterTrackedFont(titleText, 13, "OUTLINE")
                titleText:SetText(title)
                titleText:SetTextColor(1, 1, 1, 1)

                -- Expand/collapse arrow, placed right after the title
                local arrowText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                arrowText:SetPoint("LEFT", titleText, "RIGHT", 8, 0)
                RegisterTrackedFont(arrowText, 11, "OUTLINE")
                arrowText:SetText(expanded and CreateAtlasMarkup("auctionhouse-ui-sortarrow", 10, 10) or CreateAtlasMarkup("common-icon-forwardarrow", 8, 13))
                arrowText:SetTextColor(1, 1, 1, 0.65)

                -- Content frame (children of this are shown/hidden together)
                local content = CreateFrame("Frame", nil, settingsFrame, "BackdropTemplate")
                content:SetBackdrop({
                    bgFile   = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, tileSize = 16, edgeSize = 8,
                    insets = {left=2, right=2, top=2, bottom=2},
                })
                content:SetBackdropColor(0.11, 0.09, 0.13, 0.72)
                content:SetBackdropBorderColor(colorRGB[1]*0.45, colorRGB[2]*0.45, colorRGB[3]*0.45, 0.55)

                -- Left accent stripe
                local stripe = content:CreateTexture(nil, "BORDER")
                stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
                stripe:SetVertexColor(colorRGB[1], colorRGB[2], colorRGB[3], 0.85)
                stripe:SetPoint("TOPLEFT",    content, "TOPLEFT",    3, -3)
                stripe:SetPoint("BOTTOMLEFT", content, "BOTTOMLEFT", 3,  3)
                stripe:SetWidth(3)

                local sectionData = {
                    key           = key,
                    header        = header,
                    content       = content,
                    titleText     = titleText,
                    arrowText     = arrowText,
                    colorRGB      = colorRGB,
                    expanded      = expanded,
                    contentHeight = 100,  -- estimated; recalculated below
                }

                header:SetScript("OnClick", function()
                    sectionData.expanded = not sectionData.expanded
                    ss[key] = sectionData.expanded
                    RecalcPositions()
                end)

                table.insert(allSections, sectionData)
                return sectionData
            end

            -- 7.0: the sections sit in two columns when each gets at least
            -- SECTION_MIN_W, each section then in one inner column (its
            -- right column stacked under the left, sec.SetStacked); in one
            -- full-width column otherwise, each with its two inner columns.
            -- The widest section in one column is ~300 (Queue Timer's sound
            -- dropdown and Show Preview button). Columns are fixed, so a
            -- section doesn't jump sides when another one opens.
            local SECTION_MIN_W, SECTION_GAP = 320, 10
            local RIGHT_COLUMN = { queueTimer = true, display = true }
            local twoUp
            local MeasureSections   -- set once every section is built (LAYOUT below)

            -- Restack all sections after a toggle or a width change
            RecalcPositions = function()
                local colW = (settingsFrame:GetWidth() - 16 - SECTION_GAP) / 2
                if (colW >= SECTION_MIN_W) ~= twoUp then
                    twoUp = colW >= SECTION_MIN_W
                    for _, sec in ipairs(allSections) do
                        if sec.SetStacked then sec.SetStacked(twoUp) end
                    end
                    -- Their inner layout changed, so did their heights
                    if MeasureSections then
                        C_Timer.After(0, function()
                            MeasureSections()
                            RecalcPositions()
                        end)
                    end
                end
                local columnY = { -8, -8 }
                for _, sec in ipairs(allSections) do
                    local col = (twoUp and RIGHT_COLUMN[sec.key]) and 2 or 1
                    local x = col == 2 and (8 + colW + SECTION_GAP) or 8
                    local yPos = columnY[col]
                    sec.header:ClearAllPoints()
                    sec.header:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", x, yPos)
                    yPos = yPos - 28

                    sec.content:ClearAllPoints()
                    sec.content:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", x, yPos)
                    if twoUp then
                        sec.header:SetWidth(colW)
                        sec.content:SetWidth(colW)
                    else
                        sec.header:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", -8, yPos + 28)
                        sec.content:SetPoint("TOPRIGHT", settingsFrame, "TOPRIGHT", -8, yPos)
                    end

                    if sec.expanded then
                        sec.content:SetHeight(sec.contentHeight)
                        sec.content:Show()
                        yPos = yPos - sec.contentHeight
                    else
                        sec.content:SetHeight(0.01)
                        sec.content:Hide()
                    end
                    if sec.arrowText then
                        sec.arrowText:SetText(sec.expanded and CreateAtlasMarkup("auctionhouse-ui-sortarrow", 10, 10) or CreateAtlasMarkup("common-icon-forwardarrow", 8, 13))
                    end
                    yPos = yPos - 5  -- gap between sections
                    columnY[col] = yPos
                end
                -- Footer credit always visible below all sections (the
                -- longer column)
                local yPos = math.min(columnY[1], columnY[2])
                if f.developerCredit then
                    f.developerCredit:ClearAllPoints()
                    f.developerCredit:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 18, yPos - 10)
                end
                settingsFrame:SetHeight(math.max(math.abs(yPos) + 40, 400))
            end
            -- The window's width decides between one and two columns
            scrollFrame:HookScript("OnSizeChanged", function() RecalcPositions() end)

            -- ============================================================
            -- SECTION: DISPLAY
            -- ============================================================
            local sDisp  = MakeSection("display",       "DISPLAY",       {0.15, 0.45, 0.65}, "Interface\\Icons\\Ability_Hunter_EagleEye")
            local dispContent = sDisp.content

            local hideRealmCheckbox = CreateFrame("CheckButton", nil, dispContent, "InterfaceOptionsCheckButtonTemplate")
            hideRealmCheckbox:SetPoint("TOPLEFT", dispContent, "TOPLEFT", 12, -10)
            hideRealmCheckbox.Text:SetText("Hide Realm Names")
            hideRealmCheckbox.tooltipText = "Hide realm names in character display"
            if not PVPHUB_SETTINGS.mainWindow then PVPHUB_SETTINGS.mainWindow = {} end
            hideRealmCheckbox:SetChecked(PVPHUB_SETTINGS.mainWindow.hideServerNames or false)
            hideRealmCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.mainWindow.hideServerNames = self:GetChecked()
                if f.currentTab == "characters" and f.UpdateContent then f:UpdateContent() end
            end)

            local hideNoRatingsCheckbox = CreateFrame("CheckButton", nil, dispContent, "InterfaceOptionsCheckButtonTemplate")
            hideNoRatingsCheckbox:SetPoint("TOPLEFT", hideRealmCheckbox, "BOTTOMLEFT", 0, -2)
            hideNoRatingsCheckbox.Text:SetText("Hide Characters with No Ratings")
            hideNoRatingsCheckbox.tooltipText = "Hide characters that have no rating in any PvP bracket (the character you're logged in with always shows)"
            hideNoRatingsCheckbox:SetChecked(PVPHUB_SETTINGS.mainWindow.hideNoRatings or false)
            hideNoRatingsCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.mainWindow.hideNoRatings = self:GetChecked()
                if f.currentTab == "characters" and f.UpdateContent then f:UpdateContent() end
            end)

            local enableGroupsCheckbox = CreateFrame("CheckButton", nil, dispContent, "InterfaceOptionsCheckButtonTemplate")
            enableGroupsCheckbox:SetPoint("TOPLEFT", hideNoRatingsCheckbox, "BOTTOMLEFT", 0, -2)
            enableGroupsCheckbox.Text:SetText("Enable Character Groups")
            enableGroupsCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                GameTooltip:SetText("Enable Character Groups", 1, 1, 1)
                GameTooltip:AddLine("Organize your characters into custom groups that can be collapsed and expanded.", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(" ", 1, 1, 1)
                GameTooltip:AddLine("Click the '+ New Group' button to create groups, then right-click characters to move them between groups.", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            enableGroupsCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)
            if not PVPHUB_SETTINGS.characterGroups then
                PVPHUB_SETTINGS.characterGroups = {
                    groups = {{name = "No Group", characters = {}, collapsed = false, isDefault = true}},
                    enabled = false,
                }
            end
            enableGroupsCheckbox:SetChecked(PVPHUB_SETTINGS.characterGroups.enabled or false)
            -- 7.0: the card view's "Groups" switch changes this too
            enableGroupsCheckbox:HookScript("OnShow", function(self)
                self:SetChecked(PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled or false)
            end)
            enableGroupsCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.characterGroups.enabled = self:GetChecked()
                if f.currentTab == "characters" then
                    if f.UpdateContent then f:UpdateContent() end
                    if f.manageGroupsBtn then
                        f.manageGroupsBtn:SetShown(PVPHUB_SETTINGS.characterGroups.enabled)
                    end
                end
            end)

            -- Total Honor/Conquest/Gold display thresholds — a character
            -- with less than this amount of a currency is left out of that
            -- currency's Total summary (and its breakdown popup), so a pile
            -- of 1-copper or single-digit-honor alts doesn't dilute the
            -- number. 0 (default) includes everyone, matching prior behavior.
            local function CreateThresholdRow(anchorTo, labelText, tooltipText, settingsKey)
                local label = dispContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                label:SetPoint("TOPLEFT", anchorTo, "BOTTOMLEFT", 0, -12)
                label:SetText(labelText)

                local editBox = CreateFrame("EditBox", nil, dispContent, "InputBoxTemplate")
                editBox:SetSize(60, 20)
                -- Fixed offset from each label's own LEFT edge (not its RIGHT
                -- edge) — since every label starts at the same x, this lines
                -- all three editboxes up in one column regardless of how
                -- long "Honor Threshold:" vs. "Conquest Threshold:" is.
                editBox:SetPoint("LEFT", label, "LEFT", 150, -1)
                editBox:SetAutoFocus(false)
                editBox:SetNumeric(true)
                editBox:SetMaxLetters(9)

                local function CurrentValue()
                    return (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow[settingsKey]) or 0
                end
                editBox:SetText(tostring(CurrentValue()))
                editBox:SetCursorPosition(0)

                local function SaveValue()
                    local val = tonumber(editBox:GetText()) or 0
                    if val < 0 then val = 0 end
                    if not PVPHUB_SETTINGS.mainWindow then PVPHUB_SETTINGS.mainWindow = {} end
                    PVPHUB_SETTINGS.mainWindow[settingsKey] = val
                    editBox:SetText(tostring(val))
                    editBox:ClearFocus()
                    if f.currentTab == "characters" and f.UpdateContent then f:UpdateContent() end
                end
                editBox:SetScript("OnEnterPressed", SaveValue)
                editBox:SetScript("OnEditFocusLost", SaveValue)
                editBox:SetScript("OnEscapePressed", function(self)
                    self:SetText(tostring(CurrentValue()))
                    self:ClearFocus()
                end)
                editBox:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                    GameTooltip:SetText(labelText, 1, 1, 1)
                    GameTooltip:AddLine(tooltipText, 0.7, 0.7, 0.7, true)
                    GameTooltip:Show()
                end)
                editBox:SetScript("OnLeave", function() GameTooltip:Hide() end)

                return label, editBox
            end

            -- Each row anchors to the previous row's LABEL (not its editbox,
            -- which sits further right) so every label stays in one flush
            -- left-aligned column instead of drifting right with each row.
            local honorLabel, honorThresholdBox = CreateThresholdRow(enableGroupsCheckbox,
                "Honor Threshold:",
                "Only count characters with more than this much Honor toward Total Honor. 0 includes everyone.",
                "honorThreshold")
            local conquestLabel, conquestThresholdBox = CreateThresholdRow(honorLabel,
                "Conquest Threshold:",
                "Only count characters with more than this much Conquest toward Total Conquest. 0 includes everyone.",
                "conquestThreshold")
            local goldLabel, goldThresholdBox = CreateThresholdRow(conquestLabel,
                "Gold Threshold:",
                "Only count characters with more than this much Gold toward Total Gold. Value is in gold, not copper. 0 includes everyone.",
                "goldThreshold")
            -- Two columns: the thresholds form the right one, starting at the
            -- section's middle, level with the first checkbox.
            honorLabel:ClearAllPoints()
            honorLabel:SetPoint("TOPLEFT", dispContent, "TOP", 4, -16)

            -- ============================================================
            -- SECTION: NOTIFICATIONS
            -- ============================================================
            local sNotif = MakeSection("notifications",  "NOTIFICATIONS",  {0.65, 0.45, 0.10}, "Interface\\Icons\\INV_Misc_Horn_01")
            local notifContent = sNotif.content

            local disableHonorWarningsCheckbox = CreateFrame("CheckButton", nil, notifContent, "InterfaceOptionsCheckButtonTemplate")
            disableHonorWarningsCheckbox:SetPoint("TOPLEFT", notifContent, "TOPLEFT", 12, -10)
            disableHonorWarningsCheckbox.Text:SetText("Disable Honor Cap Warnings")
            disableHonorWarningsCheckbox.tooltipText = "Disable the popup warning when characters reach 14k Honor"
            PVPHUB_SETTINGS.disableHonorWarnings = PVPHUB_SETTINGS.disableHonorWarnings or false
            disableHonorWarningsCheckbox:SetChecked(PVPHUB_SETTINGS.disableHonorWarnings)
            disableHonorWarningsCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.disableHonorWarnings = self:GetChecked()
                if PVPHUB_SETTINGS.disableHonorWarnings then
                    PVPHubPrint("|cffff0000[PVPHUB]|r Honor cap warnings disabled.")
                else
                    PVPHubPrint("|cffff0000[PVPHUB]|r Honor cap warnings enabled.")
                end
            end)

            local disablePrintCheckbox = CreateFrame("CheckButton", nil, notifContent, "InterfaceOptionsCheckButtonTemplate")
            disablePrintCheckbox:SetPoint("TOPLEFT", notifContent, "TOP", 0, -10) -- right column
            disablePrintCheckbox.Text:SetText("Disable Chat Notifications")
            PVPHUB_SETTINGS.disablePrintMessages = PVPHUB_SETTINGS.disablePrintMessages or false
            disablePrintCheckbox:SetChecked(PVPHUB_SETTINGS.disablePrintMessages)
            disablePrintCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.disablePrintMessages = self:GetChecked()
            end)
            disablePrintCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Disable Chat Notifications", 1, 1, 1)
                GameTooltip:AddLine("Hide addon messages that appear in your chat window", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(" ", 1, 1, 1)
                GameTooltip:AddLine("Examples of messages that will be hidden:", 1, 0.82, 0)
                GameTooltip:AddLine("\226\128\162 MMR recorded! New MMR: 1850 (+15)", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 Note saved: Good healer", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 Character hidden/unhidden", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 PvP ratings updated", 0.9, 0.9, 0.9, true)
                GameTooltip:Show()
            end)
            disablePrintCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- ============================================================
            -- SECTION: QUEUE TIMER
            -- ============================================================
            local sQT    = MakeSection("queueTimer",     "QUEUE TIMER",    {0.15, 0.55, 0.20}, "Interface\\Icons\\INV_Misc_PocketWatch_01")
            local qtContent = sQT.content
            -- NEW tag for the 6.7 additions (Fade style, Indicator option)
            PVPHUB.CreateNewBadge(sQT.header, { "qtStyle", "qtIndicator" })
                :SetPoint("LEFT", sQT.arrowText, "RIGHT", 8, 0)

            -- Master toggle
            if PVPHUB_SETTINGS.queueTimerEnabled == nil then PVPHUB_SETTINGS.queueTimerEnabled = true end
            local queueTimerCheckbox = CreateFrame("CheckButton", nil, qtContent, "InterfaceOptionsCheckButtonTemplate")
            queueTimerCheckbox:SetPoint("TOPLEFT", qtContent, "TOPLEFT", 12, -10)
            queueTimerCheckbox.Text:SetText("Show Queue Timer")
            queueTimerCheckbox.tooltipText = "Show a draggable queue timer widget when you are in a PvP queue"
            queueTimerCheckbox:SetChecked(PVPHUB_SETTINGS.queueTimerEnabled)
            queueTimerCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.queueTimerEnabled = self:GetChecked()
                if PVPHUB_SETTINGS.queueTimerEnabled then
                    if PVPHUB.QueueTimer then PVPHUB.QueueTimer:Update() end
                else
                    if PVPHUB.QueueTimer then PVPHUB.QueueTimer:Hide() end
                end
            end)
            queueTimerCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Show Queue Timer", 1, 1, 1)
                GameTooltip:AddLine("Displays a small draggable widget while you are in a PvP queue", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("The timer shows:", 1, 0.82, 0)
                GameTooltip:AddLine("\226\128\162 Queue name (Solo Shuffle, 2v2, 3v3, BlitzBG)", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 Average estimated wait time", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 Your elapsed time in queue", 0.9, 0.9, 0.9, true)
                GameTooltip:AddLine("\226\128\162 Countdown to accept when the queue pops", 0.9, 0.9, 0.9, true)
                GameTooltip:Show()
            end)
            queueTimerCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Style dropdown: "PVPHUB" (default, themed chrome), "Detail"
            -- (flat minimal card with a last-match MMR line), "Compact" (one
            -- line) or "Fade" (frameless, sides fade out).
            if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
            if PVPHUB_SETTINGS.queueTimer.style == nil then PVPHUB_SETTINGS.queueTimer.style = "pvphub" end

            local qtStyleLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            qtStyleLabel:SetPoint("TOPLEFT", queueTimerCheckbox, "BOTTOMLEFT", 22, -8)
            qtStyleLabel:SetText("Style:")
            qtStyleLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local qtStyleNames = { pvphub = "PVPHUB", simple = "Detail", compact = "Compact", fade = "Fade" }
            local qtStyleDropdown = CreateFrame("Frame", "PVPHUBQueueStyleDropdown", qtContent, "UIDropDownMenuTemplate")
            qtStyleDropdown:SetPoint("LEFT", qtStyleLabel, "RIGHT", -10, 0)
            UIDropDownMenu_SetWidth(qtStyleDropdown, 130)
            ApplyModernDropdownStyling(qtStyleDropdown)
            UIDropDownMenu_SetText(qtStyleDropdown, qtStyleNames[PVPHUB_SETTINGS.queueTimer.style] or "PVPHUB")
            local qtStyleOptions = {
                { value = "pvphub",  text = "PVPHUB" },
                { value = "simple",  text = "Detail" },
                { value = "compact", text = "Compact" },
                { value = "fade",    text = "Fade" },
            }
            PVPHUB.AttachModernMenu(qtStyleDropdown, function(_, root)
                PVPHUB.MarkNewBadgeSeen("qtStyle")
                for _, opt in ipairs(qtStyleOptions) do
                    root:CreateRadio(opt.text,
                        function() return PVPHUB_SETTINGS.queueTimer.style == opt.value end,
                        function()
                            PVPHUB_SETTINGS.queueTimer.style = opt.value
                            UIDropDownMenu_SetText(qtStyleDropdown, opt.text)
                            if PVPHUB.QueueTimer then
                                PVPHUB.QueueTimer:ApplyTheme()
                                PVPHUB.QueueTimer:Update()
                            end
                        end)
                end
            end)
            qtStyleDropdown:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Queue Timer Style", 1, 1, 1)
                GameTooltip:AddLine("PVPHUB: the default themed look with colored accents", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Detail: a minimal dark card showing your last match's MMR change", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Compact: everything squeezed onto a single line", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Fade: no frame, the card fades out to the left and right", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtStyleDropdown:SetScript("OnLeave", function() GameTooltip:Hide() end)
            f.qtStyleDropdown = qtStyleDropdown

            -- Waiting indicator: dots / breathing background / both / none
            if PVPHUB_SETTINGS.queueTimer.queuedIndicator == nil then PVPHUB_SETTINGS.queueTimer.queuedIndicator = "dots" end
            local qtIndicatorLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            qtIndicatorLabel:SetPoint("TOPLEFT", qtStyleLabel, "BOTTOMLEFT", 0, -12)
            qtIndicatorLabel:SetText("Indicator:")
            qtIndicatorLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local qtIndicatorOptions = {
                { value = "dots",      text = "Dots" },
                { value = "breathing", text = "Breathing" },
                { value = "both",      text = "Both" },
                { value = "none",      text = "None" },
            }
            local function IndicatorText(value)
                for _, opt in ipairs(qtIndicatorOptions) do
                    if opt.value == value then return opt.text end
                end
                return "Dots"
            end
            local qtIndicatorDropdown = CreateFrame("Frame", "PVPHUBQueueIndicatorDropdown", qtContent, "UIDropDownMenuTemplate")
            UIDropDownMenu_SetWidth(qtIndicatorDropdown, 130)
            ApplyModernDropdownStyling(qtIndicatorDropdown)
            UIDropDownMenu_SetText(qtIndicatorDropdown, IndicatorText(PVPHUB_SETTINGS.queueTimer.queuedIndicator))
            PVPHUB.AttachModernMenu(qtIndicatorDropdown, function(_, root)
                PVPHUB.MarkNewBadgeSeen("qtIndicator")
                for _, opt in ipairs(qtIndicatorOptions) do
                    root:CreateRadio(opt.text,
                        function() return PVPHUB_SETTINGS.queueTimer.queuedIndicator == opt.value end,
                        function()
                            PVPHUB_SETTINGS.queueTimer.queuedIndicator = opt.value
                            UIDropDownMenu_SetText(qtIndicatorDropdown, opt.text)
                            if PVPHUB.QueueTimer then PVPHUB.QueueTimer:Update() end
                        end)
                end
            end)
            qtIndicatorDropdown:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Queue Indicator", 1, 1, 1)
                GameTooltip:AddLine("How the timer shows that you're still in queue", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Dots: animated dots after the In Queue time (PVPHUB and Fade styles)", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Breathing: the timer's background softly fades out and back in every 2 seconds", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Both: dots and breathing together", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("None: no indicator", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtIndicatorDropdown:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Line both dropdowns up after the wider of the two labels
            local qtLabelWidth = math.max(qtStyleLabel:GetStringWidth(), qtIndicatorLabel:GetStringWidth())
            qtStyleDropdown:ClearAllPoints()
            qtStyleDropdown:SetPoint("LEFT", qtStyleLabel, "LEFT", qtLabelWidth - 10, 0)
            qtIndicatorDropdown:SetPoint("LEFT", qtIndicatorLabel, "LEFT", qtLabelWidth - 10, 0)
            PVPHUB.CreateNewBadge(qtContent, "qtStyle"):SetPoint("LEFT", qtStyleDropdown, "RIGHT", 6, 0)
            PVPHUB.CreateNewBadge(qtContent, "qtIndicator"):SetPoint("LEFT", qtIndicatorDropdown, "RIGHT", 6, 0)

            -- Size slider
            PVPHUB_SETTINGS.queueTimerScale = PVPHUB_SETTINGS.queueTimerScale or 1.0
            local queueTimerSizeLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            queueTimerSizeLabel:SetPoint("TOPLEFT", qtIndicatorLabel, "BOTTOMLEFT", 0, -12)
            queueTimerSizeLabel:SetText("Size:")
            queueTimerSizeLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local queueTimerSizeSlider = CreateFrame("Slider", nil, qtContent, "MinimalSliderTemplate")
            queueTimerSizeSlider:SetPoint("LEFT", queueTimerSizeLabel, "RIGHT", 8, 0)
            queueTimerSizeSlider:SetSize(120, 15)
            queueTimerSizeSlider:SetMinMaxValues(1.0, 2.5)
            queueTimerSizeSlider:SetValue(PVPHUB_SETTINGS.queueTimerScale)
            queueTimerSizeSlider:SetValueStep(0.05)
            queueTimerSizeSlider:SetObeyStepOnDrag(true)

            local queueTimerSizeValue = qtContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            queueTimerSizeValue:SetPoint("LEFT", queueTimerSizeSlider, "RIGHT", 6, 0)
            queueTimerSizeValue:SetText(string.format("%.0f%%", PVPHUB_SETTINGS.queueTimerScale * 100))
            queueTimerSizeValue:SetTextColor(1, 1, 1, 1)

            local function ApplyQueueTimerScale(value)
                PVPHUB_SETTINGS.queueTimerScale = value
                queueTimerSizeValue:SetText(string.format("%.0f%%", value * 100))
                if PVPHUB.QueueTimer and PVPHUB.QueueTimer.frame then
                    PVPHUB.QueueTimer.frame:SetScale(value)
                elseif _G.PVPHUBQueueTimerFrame then
                    _G.PVPHUBQueueTimerFrame:SetScale(value)
                end
            end
            queueTimerSizeSlider:SetScript("OnValueChanged", function(self, value)
                if not value then return end
                ApplyQueueTimerScale(value)
            end)
            queueTimerSizeSlider:SetScript("OnMouseDown", function(self, button)
                if button == "LeftButton" then self._dragging = true; self._lastScale = self:GetValue() end
            end)
            queueTimerSizeSlider:SetScript("OnMouseUp", function(self, button)
                if button == "LeftButton" then self._dragging = false; ApplyQueueTimerScale(self:GetValue()) end
            end)
            queueTimerSizeSlider:SetScript("OnUpdate", function(self)
                if not self._dragging then return end
                local value = self:GetValue()
                if value == self._lastScale then return end
                self._lastScale = value
                ApplyQueueTimerScale(value)
            end)

            -- Opacity slider
            if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
            if PVPHUB_SETTINGS.queueTimer.opacity == nil then PVPHUB_SETTINGS.queueTimer.opacity = 0.95 end

            local qtOpacityLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            qtOpacityLabel:SetPoint("TOPLEFT", queueTimerSizeLabel, "BOTTOMLEFT", 0, -12)
            qtOpacityLabel:SetText("Opacity:")
            qtOpacityLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local qtOpacitySlider = CreateFrame("Slider", nil, qtContent, "MinimalSliderTemplate")
            qtOpacitySlider:SetPoint("LEFT", qtOpacityLabel, "RIGHT", 8, 0)
            qtOpacitySlider:SetSize(120, 15)
            qtOpacitySlider:SetMinMaxValues(0.0, 1.0)
            qtOpacitySlider:SetValue(PVPHUB_SETTINGS.queueTimer.opacity)
            qtOpacitySlider:SetValueStep(0.01)
            qtOpacitySlider:SetObeyStepOnDrag(true)

            local qtOpacityValue = qtContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            qtOpacityValue:SetPoint("LEFT", qtOpacitySlider, "RIGHT", 6, 0)
            qtOpacityValue:SetText(string.format("%.0f%%", PVPHUB_SETTINGS.queueTimer.opacity * 100))
            qtOpacityValue:SetTextColor(1, 1, 1, 1)

            local function ApplyQueueTimerOpacity(value)
                if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
                PVPHUB_SETTINGS.queueTimer.opacity = value
                qtOpacityValue:SetText(string.format("%.0f%%", value * 100))
                if PVPHUB.QueueTimer and PVPHUB.QueueTimer.frame then
                    PVPHUB.QueueTimer:ApplyOpacity()
                elseif _G.PVPHUBQueueTimerFrame then
                    local qf = _G.PVPHUBQueueTimerFrame
                    qf:SetBackdropColor(0.08, 0.05, 0.05, value)
                    qf:SetBackdropBorderColor(0.35, 0.2, 0.25, value)
                end
            end
            qtOpacitySlider:SetScript("OnValueChanged", function(self, value)
                if not value then return end; ApplyQueueTimerOpacity(value)
            end)
            qtOpacitySlider:SetScript("OnMouseDown", function(self, button)
                if button == "LeftButton" then self._dragging = true; self._lastOpacity = self:GetValue() end
            end)
            qtOpacitySlider:SetScript("OnMouseUp", function(self, button)
                if button == "LeftButton" then self._dragging = false; ApplyQueueTimerOpacity(self:GetValue()) end
            end)
            qtOpacitySlider:SetScript("OnUpdate", function(self)
                if not self._dragging then return end
                local value = self:GetValue()
                if value == self._lastOpacity then return end
                self._lastOpacity = value; ApplyQueueTimerOpacity(value)
            end)
            qtOpacitySlider:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Queue Timer Opacity", 1, 1, 1)
                GameTooltip:AddLine("Adjust the transparency of the queue timer widget (0% - 100%)", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtOpacitySlider:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Hide in Arenas/BGs
            if PVPHUB_SETTINGS.queueTimer.hideInInstances == nil then
                PVPHUB_SETTINGS.queueTimer.hideInInstances = true
            end
            local hideInInstancesCheckbox = CreateFrame("CheckButton", nil, qtContent, "InterfaceOptionsCheckButtonTemplate")
            -- Right column (behavior and sound), starting at the section's
            -- middle, level with "Show Queue Timer"; the left column is the look.
            hideInInstancesCheckbox:SetPoint("TOPLEFT", qtContent, "TOP", 0, -10)
            hideInInstancesCheckbox.Text:SetText("Hide Queue Timer in Arenas/BGs")
            hideInInstancesCheckbox.tooltipText = "Automatically hide the queue timer widget while inside arenas or battlegrounds"
            hideInInstancesCheckbox:SetChecked(PVPHUB_SETTINGS.queueTimer.hideInInstances)
            hideInInstancesCheckbox:SetScript("OnClick", function(self)
                if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
                PVPHUB_SETTINGS.queueTimer.hideInInstances = self:GetChecked()
                if PVPHUB.QueueTimer then PVPHUB.QueueTimer:Update() end
            end)
            hideInInstancesCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Hide Queue Timer in Arenas/BGs", 1, 1, 1)
                GameTooltip:AddLine("Hides the queue timer widget while inside arenas or battlegrounds", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("The timer resumes displaying once you leave the instance", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            hideInInstancesCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Font Outline
            if PVPHUB_SETTINGS.queueTimer.fontOutline == nil then PVPHUB_SETTINGS.queueTimer.fontOutline = true end
            local qtOutlineCheckbox = CreateFrame("CheckButton", nil, qtContent, "InterfaceOptionsCheckButtonTemplate")
            qtOutlineCheckbox:SetPoint("TOPLEFT", hideInInstancesCheckbox, "BOTTOMLEFT", 0, -2)
            qtOutlineCheckbox.Text:SetText("Font Outline")
            qtOutlineCheckbox.tooltipText = "Add an outline to the queue timer font for better readability"
            qtOutlineCheckbox:SetChecked(PVPHUB_SETTINGS.queueTimer.fontOutline)
            qtOutlineCheckbox:SetScript("OnClick", function(self)
                if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
                PVPHUB_SETTINGS.queueTimer.fontOutline = self:GetChecked()
                if PVPHUB.QueueTimer then PVPHUB.QueueTimer:_ScaleFonts() end
            end)
            qtOutlineCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Queue Timer Font Outline", 1, 1, 1)
                GameTooltip:AddLine("Toggle the text outline on queue timer labels", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtOutlineCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Icon of the queued spec left of the bracket name
            if PVPHUB_SETTINGS.queueTimer.showSpecIcon == nil then PVPHUB_SETTINGS.queueTimer.showSpecIcon = true end
            local qtSpecIconCheckbox = CreateFrame("CheckButton", nil, qtContent, "InterfaceOptionsCheckButtonTemplate")
            qtSpecIconCheckbox:SetPoint("TOPLEFT", qtOutlineCheckbox, "BOTTOMLEFT", 0, -2)
            qtSpecIconCheckbox.Text:SetText("Show Spec Icon")
            qtSpecIconCheckbox.tooltipText = "Show the icon of the spec you're queued as next to the bracket name"
            qtSpecIconCheckbox:SetChecked(PVPHUB_SETTINGS.queueTimer.showSpecIcon)
            qtSpecIconCheckbox:SetScript("OnClick", function(self)
                if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
                PVPHUB_SETTINGS.queueTimer.showSpecIcon = self:GetChecked() and true or false
                if PVPHUB.QueueTimer then PVPHUB.QueueTimer:Update() end
            end)
            qtSpecIconCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Show Spec Icon", 1, 1, 1)
                GameTooltip:AddLine("Show the icon of the spec you're queued as, left of the bracket name", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtSpecIconCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Hide the hover tooltip on the queue timer rows
            if PVPHUB_SETTINGS.queueTimer.hideTooltip == nil then PVPHUB_SETTINGS.queueTimer.hideTooltip = false end
            local qtHideTooltipCheckbox = CreateFrame("CheckButton", nil, qtContent, "InterfaceOptionsCheckButtonTemplate")
            qtHideTooltipCheckbox:SetPoint("TOPLEFT", qtSpecIconCheckbox, "BOTTOMLEFT", 0, -2)
            qtHideTooltipCheckbox.Text:SetText("Hide Hover Tooltip")
            qtHideTooltipCheckbox.tooltipText = "Don't show a tooltip when hovering over the queue timer"
            qtHideTooltipCheckbox:SetChecked(PVPHUB_SETTINGS.queueTimer.hideTooltip)
            qtHideTooltipCheckbox:SetScript("OnClick", function(self)
                if not PVPHUB_SETTINGS.queueTimer then PVPHUB_SETTINGS.queueTimer = {} end
                PVPHUB_SETTINGS.queueTimer.hideTooltip = self:GetChecked() and true or false
            end)
            qtHideTooltipCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Hide Hover Tooltip", 1, 1, 1)
                GameTooltip:AddLine("Don't show the match history or \"No estimate\" tooltip when hovering over the queue timer", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtHideTooltipCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Match Ready Sound dropdown
            if PVPHUB_SETTINGS.queueTimer.readySound == nil then
                PVPHUB_SETTINGS.queueTimer.readySound = "PvP Queue Ready"
            end
            local qtSoundLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            qtSoundLabel:SetPoint("TOPLEFT", qtHideTooltipCheckbox, "BOTTOMLEFT", 0, -8)
            qtSoundLabel:SetText("Match Ready Sound:")
            qtSoundLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local qtSoundDropdown = CreateFrame("Frame", "PVPHUBSoundDropdown", qtContent, "UIDropDownMenuTemplate")
            qtSoundDropdown:SetPoint("LEFT", qtSoundLabel, "RIGHT", -10, 0)
            UIDropDownMenu_SetWidth(qtSoundDropdown, 120)
            UIDropDownMenu_SetText(qtSoundDropdown, PVPHUB_SETTINGS.queueTimer.readySound)
            PVPHUB.AttachModernMenu(qtSoundDropdown, function(_, root)
                for _, opt in ipairs(PVPHUB.QueueTimer.SOUND_OPTIONS) do
                    root:CreateRadio(opt.label,
                        function() return PVPHUB_SETTINGS.queueTimer.readySound == opt.label end,
                        function()
                            PVPHUB_SETTINGS.queueTimer.readySound = opt.label
                            UIDropDownMenu_SetText(qtSoundDropdown, opt.label)
                            if opt.id then PlaySound(opt.id, "Master") end
                        end)
                end
            end)

            -- Queue Pop Volume slider
            if PVPHUB_SETTINGS.queueTimer.readySoundVolume == nil then
                PVPHUB_SETTINGS.queueTimer.readySoundVolume = 100
            end
            local qtVolLabel = qtContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            qtVolLabel:SetPoint("TOPLEFT", qtSoundLabel, "BOTTOMLEFT", 0, -8)
            qtVolLabel:SetText("Queue Pop Volume:")
            qtVolLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local qtVolSlider = CreateFrame("Slider", nil, qtContent, "MinimalSliderTemplate")
            qtVolSlider:SetPoint("LEFT", qtVolLabel, "RIGHT", 8, 0)
            qtVolSlider:SetSize(110, 15)
            qtVolSlider:SetMinMaxValues(0, 100)
            qtVolSlider:SetValueStep(5)
            qtVolSlider:SetObeyStepOnDrag(true)
            qtVolSlider:SetValue(PVPHUB_SETTINGS.queueTimer.readySoundVolume)

            local qtVolValue = qtContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            qtVolValue:SetPoint("LEFT", qtVolSlider, "RIGHT", 8, 0)
            qtVolValue:SetText(PVPHUB_SETTINGS.queueTimer.readySoundVolume .. "%")
            qtVolValue:SetTextColor(1, 1, 1, 1)

            qtVolSlider:SetScript("OnValueChanged", function(self, value)
                local v = math.floor(value + 0.5)
                PVPHUB_SETTINGS.queueTimer.readySoundVolume = v
                qtVolValue:SetText(v .. "%")
            end)
            qtVolSlider:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Queue Pop Volume", 1, 1, 1)
                GameTooltip:AddLine("Adjusts the volume of the match-ready sound alert", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("100% = full volume  |  0% = silent", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtVolSlider:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Play Sound button
            local qtPlaySoundBtn = CreateFrame("Button", nil, qtContent, "UIPanelButtonTemplate")
            qtPlaySoundBtn:SetSize(100, 25)
            qtPlaySoundBtn:SetPoint("TOPLEFT", qtVolLabel, "BOTTOMLEFT", 0, -10)
            qtPlaySoundBtn:SetText("Play Sound")
            qtPlaySoundBtn:GetFontString():SetTextColor(1, 1, 1)
            qtPlaySoundBtn:SetScript("OnClick", function()
                if PVPHUB.QueueTimer then
                    PVPHUB.QueueTimer:PlayReadySound()
                end
            end)
            qtPlaySoundBtn:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Play Sound", 1, 1, 1)
                GameTooltip:AddLine("Preview the match-ready alert at the current volume", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtPlaySoundBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Preview toggle button, on the "Show Queue Timer" row so it's at
            -- hand while changing settings. Its right edge lines up with the
            -- Style/Indicator dropdown boxes, which end qtLabelWidth + 190 from
            -- the checkbox's left (22 label inset - 10 dropdown offset + 180
            -- dropdown width - 2 box inset); it never gets closer than 12 px
            -- to the checkbox label, which starts 38 in (right of the pill
            -- switch, see modules/ui_kit.lua).
            local qtPreviewBtn = CreateFrame("Button", nil, qtContent, "UIPanelButtonTemplate")
            qtPreviewBtn:SetSize(120, 25)
            qtPreviewBtn:SetPoint("LEFT", queueTimerCheckbox, "LEFT",
                math.max(qtLabelWidth + 190 - 120,
                         38 + queueTimerCheckbox.Text:GetStringWidth() + 12), 0)
            qtPreviewBtn:SetText("Show Preview")
            qtPreviewBtn:GetFontString():SetTextColor(1, 1, 1)
            qtPreviewBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
            qtPreviewBtn:SetScript("OnClick", function(self, button)
                if not PVPHUB.QueueTimer then return end
                if button == "RightButton" then
                    -- Popped-queue preview: pulse and countdown, then back to normal
                    PVPHUB.QueueTimer:PreviewPop()
                    return
                end
                local active = PVPHUB.QueueTimer:TogglePreview()
                self:SetText(active and "Hide Preview" or "Show Preview")
            end)
            qtPreviewBtn:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Preview Queue Timer", 1, 1, 1)
                GameTooltip:AddLine("Show or hide a sample queue timer widget", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Useful for previewing size, opacity, and font changes", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("The preview disappears when you close settings", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(" ")
                GameTooltip:AddLine("|cffffd100Right-click:|r preview a popped queue (pulse + countdown)", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            qtPreviewBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
            f.qtPreviewBtn = qtPreviewBtn

            -- ============================================================
            -- SECTION: STYLE (saved under its old key "appearance")
            -- ============================================================
            local sApp   = MakeSection("appearance",     "STYLE",          {0.40, 0.20, 0.60}, "Interface\\Icons\\INV_Misc_Note_04")
            local appContent = sApp.content

            -- Built-in font fallback table (Friends/FRIENDS.TTF no longer ships with WoW)
            local builtInFonts = {
                ["Friz Quadrata TT"] = "Fonts\\FRIZQT__.TTF",
                ["Arial Narrow"]     = "Fonts\\ARIALN.TTF",
                ["Morpheus"]         = "Fonts\\MORPHEUS.TTF",
                ["Skurri"]           = "Fonts\\skurri.ttf",
            }

            local function GetAvailableFonts()
                local seen = {}
                local fonts = {}
                local function add(name)
                    if not seen[name] then seen[name] = true; table.insert(fonts, name) end
                end
                -- WoW built-ins
                for name in pairs(builtInFonts) do add(name) end
                -- PVPHUB bundled fonts
                for _, entry in ipairs(PVPHUB.bundledFonts or {}) do add(entry[1]) end
                -- LSM fonts from other addons
                if LibStub then
                    local LSM = LibStub("LibSharedMedia-3.0", true)
                    if LSM then
                        for _, name in ipairs(LSM:List("font") or {}) do add(name) end
                    end
                end
                table.sort(fonts)
                return fonts
            end

            local function ApplyFontChanges()
                -- Loop the stored FontString references and update in-place.
                -- No UpdateContent rebuild needed — just SetFont on live objects.
                if f.ApplyFont then f:ApplyFont() end
                if f.UpdateGreetingLayout then f:UpdateGreetingLayout() end
                -- Push the new font to everything else that tracks it: Settings/
                -- Stats tab chrome, hover tooltips, and the Queue Timer window.
                -- Streamer Mode is deliberately not touched here — it keeps its
                -- own independent font setting (compactMode.selectedFont).
                PVPHUB:RefreshTrackedFonts()
                if PVPHUB.QueueTimer and PVPHUB.QueueTimer._ScaleFonts then
                    PVPHUB.QueueTimer:_ScaleFonts()
                end
            end

            -- Font sub-label
            local fontsSubtitle = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            fontsSubtitle:SetPoint("TOPLEFT", appContent, "TOPLEFT", 18, -12)
            fontsSubtitle:SetText("Font")
            RegisterTrackedFont(fontsSubtitle, 12, "OUTLINE")
            fontsSubtitle:SetTextColor(0.70, 0.70, 0.70, 1)
            f.fontsSubtitle = fontsSubtitle

            PVPHUB_SETTINGS.selectedFont = PVPHUB_SETTINGS.selectedFont or "Friz Quadrata TT"
            if not PVPHUB.currentFontPath then PVPHUB.currentFontPath = "Fonts\\FRIZQT__.TTF" end

            local fontDropdown = PVPHUB_CreateFontPicker(appContent, fontsSubtitle, "BOTTOMLEFT", -15, -4, 200,
                function() return PVPHUB_SETTINGS.selectedFont end,
                function(name)
                    PVPHUB_SETTINGS.selectedFont = name
                    ApplyFontChanges()
                    PVPHubPrint("|cffff0000[PVPHUB]|r Font: |cffffff00" .. name .. "|r")
                end,
                GetAvailableFonts)
            ApplyModernDropdownStyling(fontDropdown)
            ApplyFontChanges()
            f.fontDropdown = fontDropdown

            -- Theme sub-label
            local themeSubtitle = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            themeSubtitle:SetPoint("TOPLEFT", fontDropdown, "BOTTOMLEFT", 0, -8)
            themeSubtitle:SetText("Theme")
            RegisterTrackedFont(themeSubtitle, 12, "OUTLINE")
            themeSubtitle:SetTextColor(0.70, 0.70, 0.70, 1)
            f.themeSubtitle = themeSubtitle

            local themeDropdown = CreateFrame("Frame", "PVPHUBThemeDropdown", appContent, "UIDropDownMenuTemplate")
            themeDropdown:SetPoint("TOPLEFT", themeSubtitle, "BOTTOMLEFT", -15, -4)
            UIDropDownMenu_SetWidth(themeDropdown, 120)
            ApplyModernDropdownStyling(themeDropdown)
            local themeNames    = {BLUE="Blue", RED="Red", DARK="Dark", MIDNIGHT="Midnight", AURORA="Aurora", GRAPHITE="Graphite", CLASS="Class"}
            local currentTheme  = PVPHUB_SETTINGS.colorTheme or "RED"
            UIDropDownMenu_SetText(themeDropdown, themeNames[currentTheme] or "Theme")
            f.themeDropdown = themeDropdown

            local function OnThemeSelect(self)
                PVPHUB_SETTINGS.colorTheme = self.value
                UIDropDownMenu_SetText(themeDropdown, themeNames[self.value] or self.value)
                ApplyTheme()

                if f then
                    local bgColor = UI_CONSTANTS.COLORS.WINDOW_BG
                    local opacity = PVPHUB_SETTINGS.windowOpacity or 0.95
                    if f.bgTex then ApplyWindowBGColor(f, bgColor[4] * opacity) end
                    if f.borderTex then
                        local b = UI_CONSTANTS.COLORS.WINDOW_BORDER
                        f.borderTex:SetVertexColor(b[1], b[2], b[3], (b[4] or 1) * 0.3)
                    end

                    -- Tab recoloring now happens via f.ApplyTabThemeColors()
                    -- below (the custom tab bar's own theme-aware refresh),
                    -- which supersedes the Blizzard-tab-texture hack that used
                    -- to live inline here.

                    if f.title      then f.title:SetTextColor(unpack(UI_CONSTANTS.COLORS.TITLE_COLOR)) end
                    if f.scaleLabel then f.scaleLabel:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR)) end

                    local children = {f:GetChildren()}
                    for _, child in ipairs(children) do
                        if child and child.SetBackdropBorderColor and child ~= f then
                            local glowColor = UI_CONSTANTS.COLORS.WINDOW_GLOW
                            local curOpacity = PVPHUB_SETTINGS.windowOpacity or 0.95
                            child:SetBackdropBorderColor(glowColor[1], glowColor[2], glowColor[3], curOpacity * 0.5)
                            break
                        end
                    end
                end

                if f.ApplyTabThemeColors then f.ApplyTabThemeColors() end

                if f.currentTab == "settings" and f.settingsFrame then
                    if f.fontsSubtitle        then f.fontsSubtitle:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR)) end
                    if f.themeSubtitle        then f.themeSubtitle:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR)) end
                    if f.transparencySubtitle then f.transparencySubtitle:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR)) end
                    if f.developerCredit      then f.developerCredit:SetTextColor(0.8, 0.8, 0.8, 1) end
                    if f.honorText then
                        f.honorText:SetTextColor(1, 1, 1, 1)
                        if f.conquestText then f.conquestText:SetTextColor(1, 1, 1, 1) end
                        if f.goldText     then f.goldText:SetTextColor(1, 1, 1, 1) end
                    end
                end

                if f.titleLine then f.titleLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.ACCENT_LINE)) end
                if f.currentTab == "characters" and f.UpdateContent then f:UpdateContent() end

                if f.closeButton then
                    local cb = f.closeButton
                    if cb.normalTex    then cb.normalTex:SetVertexColor(0.82, 0.82, 0.88, 1) end
                    if cb.pushedTex    then cb.pushedTex:SetVertexColor(0.55, 0.55, 0.60, 1) end
                    if cb.highlightTex then cb.highlightTex:SetVertexColor(1, 1, 1, 1) end
                end


                local dds = {_G["PVPHUBSortDropdown"], _G["PVPHUBColumnDropdown"], _G["PVPHUBThemeDropdown"]}
                if f.fontDropdown  then table.insert(dds, f.fontDropdown)  end
                if f.themeDropdown then table.insert(dds, f.themeDropdown) end
                for _, dd in ipairs(dds) do RefreshDropdownColors(dd) end

                PVPHubPrint("|cffff0000[PVPHUB]|r Theme changed to " .. self.value .. "!")
            end
            local themeOptions = {
                {text="Blue",     value="BLUE"},
                {text="Red",      value="RED"},
                {text="Dark",     value="DARK"},
                {text="Midnight", value="MIDNIGHT"},
                {text="Aurora",   value="AURORA"},
                {text="Graphite", value="GRAPHITE"},
                {text="Class",    value="CLASS"},
            }
            PVPHUB.AttachModernMenu(themeDropdown, function(_, root)
                for _, theme in ipairs(themeOptions) do
                    root:CreateRadio(theme.text,
                        function() return PVPHUB_SETTINGS.colorTheme == theme.value end,
                        function() OnThemeSelect({ value = theme.value }) end)
                end
            end)

            -- Transparency sub-label
            local transparencySubtitle = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            transparencySubtitle:SetPoint("TOPLEFT", themeDropdown, "BOTTOMLEFT", 15, -8)
            transparencySubtitle:SetText("Transparency")
            RegisterTrackedFont(transparencySubtitle, 12, "OUTLINE")
            transparencySubtitle:SetTextColor(0.70, 0.70, 0.70, 1)
            f.transparencySubtitle = transparencySubtitle

            PVPHUB_SETTINGS.windowOpacity = PVPHUB_SETTINGS.windowOpacity or 0.95

            local transparencySlider = CreateFrame("Slider", nil, appContent, "MinimalSliderTemplate")
            transparencySlider:SetPoint("TOPLEFT", transparencySubtitle, "BOTTOMLEFT", -5, -6)
            transparencySlider:SetSize(150, 12)
            transparencySlider:SetMinMaxValues(0.5, 1.0)
            transparencySlider:SetValue(PVPHUB_SETTINGS.windowOpacity)
            transparencySlider:SetValueStep(0.05)
            transparencySlider:SetObeyStepOnDrag(true)

            local transparencyValueLabel = appContent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
            transparencyValueLabel:SetPoint("LEFT", transparencySlider, "RIGHT", 10, 0)
            transparencyValueLabel:SetText(math.floor(PVPHUB_SETTINGS.windowOpacity * 100 + 0.5) .. "%")
            transparencyValueLabel:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))

            local function ApplyTabTransparency(opacity)
                -- opacity is ignored here: the tabs read the saved setting.
                if f.ApplyTabThemeColors then f.ApplyTabThemeColors() end
            end

            local function ApplyTransparency(opacity)
                PVPHUB_SETTINGS.windowOpacity = opacity
                transparencyValueLabel:SetText(math.floor(opacity * 100 + 0.5) .. "%")
                if f then
                    local bgColor = UI_CONSTANTS.COLORS.WINDOW_BG
                    if f.bgTex then
                        ApplyWindowBGColor(f, opacity)
                    end
                    if f.glowLayers then
                        local g = UI_CONSTANTS.COLORS.WINDOW_GLOW
                        local alphas = {0.25, 0.14, 0.07, 0.03}
                        for i, tex in ipairs(f.glowLayers) do
                            tex:SetVertexColor(g[1], g[2], g[3], (alphas[i] or 0.05) * opacity)
                        end
                    end
                    ApplyTabTransparency(opacity)
                end
            end
            transparencySlider:SetScript("OnValueChanged", function(self, value)
                if not value then return end; ApplyTransparency(value)
            end)
            transparencySlider:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Window Transparency", 1, 1, 1)
                GameTooltip:AddLine("Adjust window opacity (50% - 100%)", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Lower values = more transparent", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            transparencySlider:SetScript("OnLeave", function() GameTooltip:Hide() end)
            f.transparencySlider      = transparencySlider
            f.transparencyValueLabel  = transparencyValueLabel
            ApplyTransparency(PVPHUB_SETTINGS.windowOpacity)

            -- Re-anchor: Theme → Font → Transparency (no font size slider anymore)
            themeSubtitle:ClearAllPoints()
            themeSubtitle:SetPoint("TOPLEFT", appContent, "TOPLEFT", 18, -12)
            themeDropdown:ClearAllPoints()
            themeDropdown:SetPoint("TOPLEFT", themeSubtitle, "BOTTOMLEFT", -15, -4)
            fontsSubtitle:ClearAllPoints()
            fontsSubtitle:SetPoint("TOPLEFT", themeDropdown, "BOTTOMLEFT", 15, -8)
            fontDropdown:ClearAllPoints()
            fontDropdown:SetPoint("TOPLEFT", fontsSubtitle, "BOTTOMLEFT", -15, -4)
            transparencySubtitle:ClearAllPoints()
            transparencySubtitle:SetPoint("TOPLEFT", fontDropdown, "BOTTOMLEFT", 15, -8)

            -- Match History sub-label
            local matchHistorySubtitle = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            matchHistorySubtitle:SetPoint("TOPLEFT", transparencySlider, "BOTTOMLEFT", 5, -16)
            matchHistorySubtitle:SetText("Match History")
            RegisterTrackedFont(matchHistorySubtitle, 12, "OUTLINE")
            matchHistorySubtitle:SetTextColor(0.70, 0.70, 0.70, 1)

            PVPHUB_SETTINGS.matchHistoryEntries = PVPHUB_SETTINGS.matchHistoryEntries or 1

            local historyLabel = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            historyLabel:SetPoint("TOPLEFT", matchHistorySubtitle, "BOTTOMLEFT", 0, -8)
            historyLabel:SetText("Entries:")
            historyLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local historySlider = CreateFrame("Slider", nil, appContent, "MinimalSliderTemplate")
            historySlider:SetPoint("LEFT", historyLabel, "RIGHT", 10, 0)
            historySlider:SetSize(80, 15)
            historySlider:SetMinMaxValues(1, 5)
            historySlider:SetValue(PVPHUB_SETTINGS.matchHistoryEntries)
            historySlider:SetValueStep(1)
            historySlider:SetObeyStepOnDrag(true)

            local historyValue = appContent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            historyValue:SetPoint("LEFT", historySlider, "RIGHT", 5, 0)
            historyValue:SetText(PVPHUB_SETTINGS.matchHistoryEntries)
            historyValue:SetTextColor(1, 1, 1, 1)

            local isDragging = false
            historySlider:SetScript("OnValueChanged", function(self, value)
                if not value then return end
                local newValue = math.floor(value + 0.5)
                PVPHUB_SETTINGS.matchHistoryEntries = newValue
                historyValue:SetText(newValue)
            end)
            historySlider:SetScript("OnMouseDown", function() isDragging = true end)
            historySlider:SetScript("OnMouseUp", function(self)
                if isDragging then isDragging = false; PVPHUB.ShowDialog("PVPHUB_RELOAD_UI") end
            end)
            historySlider:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Match History Entries", 1, 1, 1)
                GameTooltip:AddLine("Number of matches in bracket tooltips (1-5)", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Requires /reload to apply", 1, 0.8, 0, true)
                GameTooltip:Show()
            end)
            historySlider:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Date Format
            local dateFormatLabel = appContent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
            -- Right column (Date Format and the window checkboxes), starting at
            -- the section's middle, level with "Theme"
            dateFormatLabel:SetPoint("TOPLEFT", appContent, "TOP", 4, -12)
            dateFormatLabel:SetText("Date Format:")
            dateFormatLabel:SetTextColor(0.85, 0.85, 0.85, 1)

            local dateFormatDropdown = CreateFrame("Frame", nil, appContent, "UIDropDownMenuTemplate")
            dateFormatDropdown:SetPoint("TOPLEFT", dateFormatLabel, "BOTTOMLEFT", -15, -3)
            UIDropDownMenu_SetWidth(dateFormatDropdown, 135)
            ApplyModernDropdownStyling(dateFormatDropdown)
            f.dateFormatDropdown = dateFormatDropdown

            if not PVPHUB_SETTINGS.dateFormat or PVPHUB_SETTINGS.dateFormat == "AUTO" then
                local locale = GetLocale()
                if locale == "enUS" or locale == "esMX" then
                    PVPHUB_SETTINGS.dateFormat = "US"
                else
                    PVPHUB_SETTINGS.dateFormat = "EU"
                end
            end
            local dateFormatOptions = {EU = "DD.MM.YY (EU)", US = "MM.DD.YY (US)"}
            UIDropDownMenu_SetText(dateFormatDropdown, dateFormatOptions[PVPHUB_SETTINGS.dateFormat])

            local function OnDateFormatSelect(self)
                PVPHUB_SETTINGS.dateFormat = self.value
                UIDropDownMenu_SetText(dateFormatDropdown, dateFormatOptions[self.value])
                PVPHubPrint("|cffff0000[PVPHUB]|r Date format: " .. dateFormatOptions[self.value])
                PVPHUB.ShowDialog("PVPHUB_RELOAD_UI")
            end
            PVPHUB.AttachModernMenu(dateFormatDropdown, function(_, root)
                for _, opt in ipairs({ { text = "DD.MM.YY (EU)", value = "EU" }, { text = "MM.DD.YY (US)", value = "US" } }) do
                    root:CreateRadio(opt.text,
                        function() return PVPHUB_SETTINGS.dateFormat == opt.value end,
                        function() OnDateFormatSelect({ value = opt.value }) end)
                end
            end)

            -- Hide Welcome Message checkbox
            local hideWelcomeCheckbox = CreateFrame("CheckButton", nil, appContent, "InterfaceOptionsCheckButtonTemplate")
            hideWelcomeCheckbox:SetPoint("TOPLEFT", dateFormatDropdown, "BOTTOMLEFT", 15, -6)
            hideWelcomeCheckbox.Text:SetText("Hide Welcome Message")
            hideWelcomeCheckbox.tooltipText = "Hide the 'Welcome, Name!' greeting in the Characters tab"
            if not PVPHUB_SETTINGS.mainWindow then PVPHUB_SETTINGS.mainWindow = {} end
            hideWelcomeCheckbox:SetChecked(PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage or false)
            hideWelcomeCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage = self:GetChecked()
                if f.greeting and f.currentTab == "characters" then
                    if PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage then
                        f.greeting:Hide()
                        if f.titleLine then f.titleLine:Hide() end
                    else
                        f.greeting:Show()
                        if f.titleLine then f.titleLine:Show() end
                    end
                end
            end)

            -- Rounded Frame checkbox
            local roundedFrameCheckbox = CreateFrame("CheckButton", nil, appContent, "InterfaceOptionsCheckButtonTemplate")
            roundedFrameCheckbox:SetPoint("TOPLEFT", hideWelcomeCheckbox, "BOTTOMLEFT", 0, -2)
            roundedFrameCheckbox.Text:SetText("Rounded Frame")
            roundedFrameCheckbox.tooltipText = "Use rounded corners on the main window frame"
            if not PVPHUB_SETTINGS.mainWindow then PVPHUB_SETTINGS.mainWindow = {} end
            if PVPHUB_SETTINGS.mainWindow.roundedFrame == nil then PVPHUB_SETTINGS.mainWindow.roundedFrame = true end
            roundedFrameCheckbox:SetChecked(PVPHUB_SETTINGS.mainWindow.roundedFrame)
            roundedFrameCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.mainWindow.roundedFrame = self:GetChecked() and true or false
                if f.ApplyFrameStyle then f:ApplyFrameStyle() end
            end)

            -- Window Glow checkbox
            local windowGlowCheckbox = CreateFrame("CheckButton", nil, appContent, "InterfaceOptionsCheckButtonTemplate")
            windowGlowCheckbox:SetPoint("TOPLEFT", roundedFrameCheckbox, "BOTTOMLEFT", 0, -2)
            windowGlowCheckbox.Text:SetText("Window Glow")
            windowGlowCheckbox.tooltipText = "Show the soft glow and border outline around the main window's edge"
            if PVPHUB_SETTINGS.mainWindow.showGlow == nil then PVPHUB_SETTINGS.mainWindow.showGlow = true end
            windowGlowCheckbox:SetChecked(PVPHUB_SETTINGS.mainWindow.showGlow)
            windowGlowCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.mainWindow.showGlow = self:GetChecked() and true or false
                ApplyWindowGlowVisibility(f)
            end)

            -- Plain Rating Colors checkbox: all ratings in white
            local plainRatingsCheckbox = CreateFrame("CheckButton", nil, appContent, "InterfaceOptionsCheckButtonTemplate")
            plainRatingsCheckbox:SetPoint("TOPLEFT", windowGlowCheckbox, "BOTTOMLEFT", 0, -2)
            plainRatingsCheckbox.Text:SetText("Plain Rating Colors")
            plainRatingsCheckbox.tooltipText = "Show every rating in white instead of coloring it by rating"
            plainRatingsCheckbox:SetChecked(PVPHUB_SETTINGS.plainRatingColors or false)
            plainRatingsCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.plainRatingColors = self:GetChecked() and true or false
                if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() and PVPHUB.UpdateCompactWindow then
                    PVPHUB:UpdateCompactWindow()
                end
            end)
            plainRatingsCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Plain Rating Colors", 1, 1, 1)
                GameTooltip:AddLine("Shows every rating in white instead of the green, blue, purple and orange rating colors", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine("Applies to the main window, cards, Season tab, Streamer Mode and tooltips", 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end)
            plainRatingsCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- ============================================================
            -- SECTION: ADVANCED
            -- ============================================================
            local sAdv   = MakeSection("advanced",       "ADVANCED",       {0.55, 0.15, 0.15}, "Interface\\Icons\\Trade_Engineering")
            local advContent = sAdv.content

            -- Disable Streamer Mode
            if PVPHUB_SETTINGS.disableStreamerMode == nil then PVPHUB_SETTINGS.disableStreamerMode = false end
            local disableStreamerModeCheckbox = CreateFrame("CheckButton", nil, advContent, "InterfaceOptionsCheckButtonTemplate")
            disableStreamerModeCheckbox:SetPoint("TOPLEFT", advContent, "TOPLEFT", 12, -10)
            disableStreamerModeCheckbox.Text:SetText("Disable Streamer Mode")
            disableStreamerModeCheckbox:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Disable Streamer Mode", 1, 0.8, 0)
                GameTooltip:AddLine("Prevents the Streamer Mode window from being opened or auto-restored on login", 1, 1, 1, true)
                GameTooltip:AddLine("Hides the Streamer Mode button inside the main window", 0.8, 0.8, 0.8, true)
                GameTooltip:Show()
            end)
            disableStreamerModeCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)
            disableStreamerModeCheckbox:SetChecked(PVPHUB_SETTINGS.disableStreamerMode)
            if f.compactToggleBtn then f.compactToggleBtn:SetShown(not PVPHUB_SETTINGS.disableStreamerMode) end
            disableStreamerModeCheckbox:SetScript("OnClick", function(self)
                PVPHUB_SETTINGS.disableStreamerMode = self:GetChecked()
                if f.compactToggleBtn then
                    f.compactToggleBtn:SetShown(not PVPHUB_SETTINGS.disableStreamerMode)
                end
                if PVPHUB_SETTINGS.disableStreamerMode then
                    PVPHUB_SETTINGS.compactWindowStayOpen = false
                    if PVPHUB.compactWindow and PVPHUB.compactWindow:IsShown() then
                        PVPHUB.compactWindow:Hide()
                    end
                end
            end)

            -- Manage Hidden Characters button
            local hiddenCharsButton = CreateFrame("Button", nil, advContent, "UIPanelButtonTemplate")
            hiddenCharsButton:SetSize(190, 25)
            hiddenCharsButton:SetPoint("TOPLEFT", advContent, "TOP", 0, -10) -- right column
            hiddenCharsButton:SetText("Manage Hidden Characters")
            hiddenCharsButton:SetScript("OnClick", function() ShowHiddenCharactersWindow() end)
            hiddenCharsButton:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Manage Hidden Characters", 1, 0.8, 0)
                GameTooltip:AddLine("View and unhide characters that are currently hidden", 1, 1, 1, true)
                GameTooltip:Show()
            end)
            -- 7.0: Manage Characters (modules/characters.lua) covers hidden
            -- characters too, plus transfers and deleting
            if PVPHUB.Characters then
                hiddenCharsButton:SetText("Manage Characters")
                hiddenCharsButton:SetScript("OnClick", function() PVPHUB.Characters.Open() end)
                hiddenCharsButton:SetScript("OnEnter", function(self)
                    GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                    GameTooltip:SetText("Manage Characters", 1, 0.8, 0)
                    GameTooltip:AddLine("Every stored character, hidden ones too: merge an old entry left behind by a server transfer, hide, or delete.", 1, 1, 1, true)
                    GameTooltip:Show()
                end)
            end
            hiddenCharsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Manage Backups — deliberately sits directly above "Reset All
            -- Data": the moment someone is looking at the destructive button
            -- is exactly when they should see that a way back exists.
            local backupsButton = CreateFrame("Button", nil, advContent, "UIPanelButtonTemplate")
            backupsButton:SetSize(190, 25)
            backupsButton:SetPoint("TOPLEFT", hiddenCharsButton, "BOTTOMLEFT", 0, -5)
            backupsButton:SetText("Manage Backups")
            backupsButton:SetScript("OnClick", function() ShowBackupsWindow() end)
            backupsButton:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Data Backups", 1, 0.8, 0)
                GameTooltip:AddLine("View saved backups and restore data that has gone missing", 1, 1, 1, true)
                GameTooltip:AddLine("Restoring never overwrites data you still have.", 0.6, 0.9, 0.6, true)
                GameTooltip:Show()
            end)
            backupsButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- 7.0: Season archive (modules/seasons.lua). It saves on its own;
            -- this saves right now and says what's in it.
            local seasonArchiveButton = CreateFrame("Button", nil, advContent, "UIPanelButtonTemplate")
            seasonArchiveButton:SetSize(190, 25)
            seasonArchiveButton:SetPoint("TOPLEFT", backupsButton, "BOTTOMLEFT", 0, -5)
            seasonArchiveButton:SetText("Save Season Archive")
            seasonArchiveButton:SetScript("OnClick", function()
                if not PVPHUB.Seasons then return end
                local chars = PVPHUB.Seasons.ArchiveAll()
                local seasons = #PVPHUB.Seasons.Summary()
                PVPHubPrint(string.format("|cff33ff66[PVPHUB]|r Season archive saved: %d character(s) across %d season(s).", chars, seasons))
            end)
            seasonArchiveButton:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Season Archive", 1, 0.8, 0)
                GameTooltip:AddLine("Every season's ratings, titles and match history are kept per character, so a new season never replaces the last one. Pick a past season in the card view's season menu.", 1, 1, 1, true)
                GameTooltip:AddLine("Saved automatically; this saves right now.", 0.6, 0.9, 0.6, true)
                local summary = PVPHUB.Seasons and PVPHUB.Seasons.Summary() or {}
                if #summary > 0 then
                    GameTooltip:AddLine(" ")
                    for _, s in ipairs(summary) do
                        GameTooltip:AddDoubleLine("Season " .. s.season, s.chars .. " character(s)", 0.85, 0.85, 0.85, 1, 1, 1)
                    end
                end
                GameTooltip:Show()
            end)
            seasonArchiveButton:SetScript("OnLeave", function() GameTooltip:Hide() end)

            -- Reset All Data button
            local resetButton = CreateFrame("Button", nil, advContent, "UIPanelButtonTemplate")
            resetButton:SetSize(190, 25)
            resetButton:SetPoint("TOPLEFT", seasonArchiveButton, "BOTTOMLEFT", 0, -5)
            resetButton:SetText("Reset All Data")
            resetButton.pvpDanger = true   -- red in the modern button style (modules/ui_kit.lua)
            resetButton:GetFontString():SetTextColor(1, 1, 1)
            resetButton:SetScript("OnClick", function() PVPHUB.ShowDialog("PVPHUB_RESET_ALL_DATA") end)
            resetButton:SetScript("OnEnter", function(self)
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Reset All Character Data", 1, 0.2, 0.2)
                GameTooltip:AddLine("This will permanently delete ALL character PvP data", 1, 1, 0, true)
                GameTooltip:AddLine("This action cannot be undone!", 1, 0.2, 0.2, true)
                GameTooltip:Show()
            end)
            resetButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
            f.resetButton = resetButton

            -- Developer credit (lives on settingsFrame, always visible below all sections)
            local developerCredit = settingsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
            developerCredit:SetPoint("TOPLEFT", settingsFrame, "TOPLEFT", 18, -800) -- placeholder; RecalcPositions sets real pos
            developerCredit:SetText("Feedback & Bugreports: twitch.tv/soundzgood  |  Discord: soundz1")
            developerCredit:SetFont("Fonts\\FRIZQT__.TTF", 11, "OUTLINE")
            developerCredit:SetTextColor(0.55, 0.55, 0.60, 1)
            f.developerCredit = developerCredit

            -- ============================================================
            -- LAYOUT: set estimated heights, initial pass, then measure
            -- ============================================================
            -- Visual display order (independent of code order above)
            allSections = {sApp, sQT, sDisp, sNotif, sAdv}

            -- Estimates for the two-column sections; measured below
            sDisp.contentHeight  = 110
            sApp.contentHeight   = 220
            sNotif.contentHeight = 45
            sQT.contentHeight    = 170
            sAdv.contentHeight   = 140

            -- Where each section's right column goes when the sections sit
            -- side by side: under the left column's last widget (dx lines
            -- it up with the left column), or back at the section's middle.
            local function Stackable(sec, head, under, dx, dy)
                local beside = { head:GetPoint(1) }
                sec.SetStacked = function(stacked)
                    head:ClearAllPoints()
                    if stacked then
                        head:SetPoint("TOPLEFT", under, "BOTTOMLEFT", dx, dy)
                    else
                        head:SetPoint(unpack(beside))
                    end
                end
            end
            Stackable(sApp,   dateFormatLabel,         historyLabel,                 0,   -16)
            Stackable(sQT,    hideInInstancesCheckbox, qtOpacityLabel,               -22, -12)
            Stackable(sDisp,  honorLabel,              enableGroupsCheckbox,         6,   -12)
            Stackable(sNotif, disablePrintCheckbox,    disableHonorWarningsCheckbox, 0,   -2)
            Stackable(sAdv,   hiddenCharsButton,       disableStreamerModeCheckbox,  0,   -8)

            -- Measured one frame after a layout, when GetBottom() is valid.
            -- Each section passes the last widget of each column; the lower
            -- one sets the height.
            MeasureSections = function()
                local function MeasureHeight(content, ...)
                    local ct = content:GetTop()
                    local lowest
                    for i = 1, select("#", ...) do
                        local wb = select(i, ...):GetBottom()
                        if wb and (not lowest or wb < lowest) then lowest = wb end
                    end
                    if ct and lowest then return math.abs(ct - lowest) + 14 end
                    return 100
                end
                sDisp.contentHeight  = MeasureHeight(dispContent,  enableGroupsCheckbox, goldThresholdBox)
                sApp.contentHeight   = MeasureHeight(appContent,   historyLabel, historySlider, plainRatingsCheckbox)
                sNotif.contentHeight = MeasureHeight(notifContent, disableHonorWarningsCheckbox, disablePrintCheckbox)
                sQT.contentHeight    = MeasureHeight(qtContent,    qtOpacityLabel, qtOpacitySlider, qtPlaySoundBtn)
                sAdv.contentHeight   = MeasureHeight(advContent,   disableStreamerModeCheckbox, resetButton)
            end
            -- The first pass picks the columns and measures a frame later
            twoUp = nil
            RecalcPositions()

            -- Auto-dismiss queue timer preview when settings panel closes
            settingsFrame:HookScript("OnHide", function()
                if PVPHUB.QueueTimer then PVPHUB.QueueTimer:StopPreview() end
                if f.qtPreviewBtn then f.qtPreviewBtn:SetText("Show Preview") end
            end)

            -- Clear two-column refs (theme code guards each with 'if f.xxx then')
            f.settingsLeftBg  = nil
            f.settingsRightBg = nil
            f.settingsTitle   = nil
            f.styleTitle      = nil

            -- Modern controls: on/off checkboxes become pill switches and the
            -- red Blizzard buttons rounded accent buttons (modules/ui_kit.lua)
            if PVPHUB.UI then PVPHUB.UI.SkinDescendants(settingsFrame) end

            -- Hide the container initially (not the scroll child)
            settingsContainer:Hide()

            end) -- end pcall(function()

            if buildOk then
                f.settingsFrame = settingsContainer
            else
                settingsContainer:Hide()
                settingsContainer:SetParent(nil)
                PVPHubPrint("|cffff0000[PVPHUB]|r Failed to build the Settings panel: " .. tostring(buildErr) .. ". Try opening Settings again, or /reload if it keeps failing.")
            end

        end
        
        -- Always initialize with CHARACTERS tab (prevents header generation bugs when reopening from settings tab)
        SwitchTab("characters")
        f.SwitchTab = SwitchTab   -- 7.0: the update popup's "Try Cards" opens the card view
        
        -- However it closes (X, Escape, /pvphub toggle)
        f:HookScript("OnHide", function(self) self:SaveWindowPos() end)
        -- Author credit aligned under the title (locked to Prototyp font with fallback),
        -- followed by the installed version read from the .toc so it never goes stale
        f.author = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f.author:SetPoint("TOPRIGHT", f.title, "BOTTOMRIGHT", 0, -2)
        local addonVersion = C_AddOns.GetAddOnMetadata("PVPHUB", "Version")
        -- Shown without a "-dev" suffix (the TOC keeps it until the release)
        local versionTag = addonVersion and ("  |cff808080v" .. addonVersion:gsub("%-dev$", "") .. "|r") or ""
        f.author:SetText("|cffBBBBBBby soundz|r" .. versionTag)
        -- Try to use Prototyp font first, fallback to Friz Quadrata TT - this font is locked and won't change
        local authorFont = "Fonts\\FRIZQT__.TTF" -- Default fallback
        -- Try LibSharedMedia for Prototyp font
        if LibStub then
            local LSM = LibStub("LibSharedMedia-3.0", true)
            if LSM then
                local success, prototypFont = pcall(function() 
                    return LSM:Fetch("font", "Prototyp") 
                end)
                if success and prototypFont then
                    authorFont = prototypFont
                end
            end
        end
        f.author:SetFont(authorFont, 11, "OUTLINE")
        f.author:SetTextColor(0.7, 0.7, 0.7, 1) -- Subtle gray color
        
        -- Add greeting with BattleNet account name - styled as a prominent headline
        f.greeting = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        SafeSetFont(f.greeting, PVPHUB_ResolveFontPath(), (12) + 4, "OUTLINE")
        f.greeting:SetShadowColor(0, 0, 0, 1) -- Stronger shadow for better readability
        f.greeting:SetShadowOffset(2, -2) -- Larger shadow offset for prominence
        
        -- Get BattleNet account name and class color
        local battleTag = select(2, BNGetInfo()) or ""
        local accountName = ""
        if battleTag and battleTag ~= "" then
            -- Extract name part before the # (e.g., "PlayerName#1234" -> "PlayerName")
            accountName = string.match(battleTag, "([^#]+)")
        end
        
        -- Get current character's class color
        local _, class = UnitClass("player")
        local classColor = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
        local colorStr = classColor.colorStr or "ffffffff"
        
        if accountName and accountName ~= "" then
            f.greeting:SetText("|c" .. colorStr .. "Welcome, " .. accountName .. "!|r")
        else
            -- Fallback to character name if BattleTag not available
            local playerName = UnitName("player")
            f.greeting:SetText("|c" .. colorStr .. "Welcome, " .. (playerName or "Champion") .. "!|r")
        end
        
        -- Add a more prominent line under the greeting for headline effect
        local titleLine = f:CreateTexture(nil, "ARTWORK")
        titleLine:SetTexture("Interface\\Buttons\\WHITE8x8")
        titleLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.ACCENT_LINE))
        titleLine:SetSize(250, 3) -- Increased height from 2 to 3 for more prominence
        f.titleLine = titleLine

        -- ============================================================
        -- STATS TAB — season recap (built lazily on first visit, like Settings)
        -- ============================================================
        -- BRACKET_META / GetSeasonDisplayName / BuildSeasonOverviewData live at
        -- file scope (near GetBracketSeasonSummary) — see the comment there.

        local function CardHeight(rows)
            return 6 + rows * 16 + 10
        end

        -- Wraps a character name in its class color, e.g. for roster rows and
        -- "most played by" callouts. Falls back to the plain name if the
        -- character's class isn't known.
        local function ColorCharName(charKey)
            if not charKey or not PVPHUB_DB then return charKey end
            local data  = PVPHUB_DB[charKey]
            local color = data and RAID_CLASS_COLORS[data.class]
            if color and color.colorStr then
                return "|c" .. color.colorStr .. charKey .. "|r"
            end
            return charKey
        end

        function f:CreateStatsFrame()
            -- 7.0: the redesigned Season tab (modules/season_tab.lua). The
            -- old layout below stays until 7.0 ships, so merges from main
            -- don't conflict; remove it then.
            if PVPHUB.SeasonTab then
                PVPHUB.SeasonTab.Create(f)
                return
            end
            local statsContainer = CreateFrame("Frame", nil, f)
            statsContainer:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -65)
            -- Right inset shrunk from -45: the scrollbar now overlays the
            -- content's own right edge (see ApplyModernScrollbarStyling)
            -- instead of needing a dedicated lane, so this can hug the
            -- window edge like the left side does.
            statsContainer:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -20, 85)

            -- Wrapped in pcall like CreateSettingsFrame: f.statsFrame only gets
            -- assigned on success, so a bad saved variable can't leave a
            -- permanently half-built tab — the next tab click retries the build.
            local buildOk, buildErr = pcall(function()

            -- Season names are built from the expansion (GetSeasonDisplayName);
            -- nothing to seed here any more.
            PVPHUB_SETTINGS.statsSections = PVPHUB_SETTINGS.statsSections or {}

            -- Forward-declared: AddCard's collapse/expand click handler (defined
            -- further down) needs to trigger a full re-render. Declaring the
            -- local this early lets it capture the same upvalue slot, filled in
            -- once RenderStatsFor itself is defined later in this function.
            local RenderStatsFor

            -- The season name is stated in the personalized headline at the top
            -- of the scroll content (RenderAllCharactersOverview) instead of a
            -- separate persistent banner, to avoid saying it twice.
            -- Small fixed lane for the scrollbar (much slimmer than the old
            -- -25) — it fades to near-invisible when idle (see
            -- ApplyModernScrollbarStyling) but still gets its own space so
            -- it never sits on top of card/tile content.
            local scrollFrame = CreateFrame("ScrollFrame", nil, statsContainer, "ScrollFrameTemplate")
            scrollFrame:SetPoint("TOPLEFT", statsContainer, "TOPLEFT", 0, -4)
            scrollFrame:SetPoint("BOTTOMRIGHT", statsContainer, "BOTTOMRIGHT", -10, 0)
            ApplyModernScrollbarStyling(scrollFrame, UI_CONSTANTS.COLORS, PVPHUB_SCROLLBAR_NUDGE(f))
            PVPHUB.EnableSmoothScroll(scrollFrame, 40)

            local statsScrollChild = CreateFrame("Frame", nil, scrollFrame)
            statsScrollChild:SetSize(750, 800)
            scrollFrame:SetScrollChild(statsScrollChild)
            scrollFrame:SetScript("OnSizeChanged", function(self, w, _)
                statsScrollChild:SetWidth(w)
            end)
            f.statsScrollFrame = scrollFrame

            -- Everything created per-render, torn down at the start of the next one.
            local cardWidgets = {}

            -- Colored header bar + body frame, mirroring the Settings tab's
            -- collapsible section look. sectionKey is a stable per-card id used
            -- to persist expand/collapse state across renders and reopens.
            -- Returns the body frame and the total vertical space consumed
            -- (header + body + gap, or just header + gap when collapsed) so the
            -- caller can stack the next card.
            local function AddCard(yPos, title, colorRGB, iconPath, bodyHeight, sectionKey)
                local expanded = (PVPHUB_SETTINGS.statsSections[sectionKey] ~= false)

                local header = CreateFrame("Button", nil, statsScrollChild, "BackdropTemplate")
                header:SetHeight(22)
                header:SetPoint("TOPLEFT",  statsScrollChild, "TOPLEFT",  0, yPos)
                header:SetPoint("TOPRIGHT", statsScrollChild, "TOPRIGHT", -20, yPos)
                header:SetBackdrop({
                    bgFile   = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, tileSize = 16, edgeSize = 8,
                    insets = {left=2, right=2, top=2, bottom=2},
                })
                header:SetBackdropColor(0, 0, 0, 0)
                header:SetBackdropBorderColor(colorRGB[1]*0.40, colorRGB[2]*0.40, colorRGB[3]*0.40, 0.35)

                local gradTex = header:CreateTexture(nil, "BACKGROUND")
                gradTex:SetAllPoints(header)
                gradTex:SetTexture("Interface\\Buttons\\WHITE8x8")
                local function ApplyGradient(hovered)
                    local mul = hovered and 0.75 or 0.55
                    local mul2 = hovered and 0.25 or 0.15
                    gradTex:SetGradient("HORIZONTAL",
                        CreateColor(colorRGB[1]*mul, colorRGB[2]*mul, colorRGB[3]*mul, hovered and 0.97 or 0.92),
                        CreateColor(colorRGB[1]*mul2, colorRGB[2]*mul2, colorRGB[3]*mul2, hovered and 0.70 or 0.60))
                end
                ApplyGradient(false)
                header:SetScript("OnEnter", function() ApplyGradient(true) end)
                header:SetScript("OnLeave", function() ApplyGradient(false) end)

                local iconTex = header:CreateTexture(nil, "OVERLAY")
                iconTex:SetSize(16, 16)
                iconTex:SetPoint("LEFT", header, "LEFT", 8, 0)
                iconTex:SetTexture(iconPath)
                iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                iconTex:SetVertexColor(1, 1, 1, 0.85)

                local titleText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                titleText:SetPoint("LEFT", iconTex, "RIGHT", 7, 0)
                RegisterTrackedFont(titleText, 12, "OUTLINE", "stats")
                titleText:SetText(title)
                titleText:SetTextColor(1, 1, 1, 1)

                local arrowText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                arrowText:SetPoint("LEFT", titleText, "RIGHT", 8, 0)
                RegisterTrackedFont(arrowText, 11, "OUTLINE", "stats")
                arrowText:SetText(expanded and CreateAtlasMarkup("auctionhouse-ui-sortarrow", 10, 10) or CreateAtlasMarkup("common-icon-forwardarrow", 8, 13))
                arrowText:SetTextColor(1, 1, 1, 0.65)

                local body = CreateFrame("Frame", nil, statsScrollChild, "BackdropTemplate")
                body:SetPoint("TOPLEFT",  header, "BOTTOMLEFT",  0, 0)
                body:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", 0, 0)
                body:SetHeight(bodyHeight)
                body:SetBackdrop({
                    bgFile   = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, tileSize = 16, edgeSize = 8,
                    insets = {left=2, right=2, top=2, bottom=2},
                })
                body:SetBackdropColor(0.11, 0.09, 0.13, 0.72)
                body:SetBackdropBorderColor(colorRGB[1]*0.45, colorRGB[2]*0.45, colorRGB[3]*0.45, 0.55)

                local stripe = body:CreateTexture(nil, "BORDER")
                stripe:SetTexture("Interface\\Buttons\\WHITE8x8")
                stripe:SetVertexColor(colorRGB[1], colorRGB[2], colorRGB[3], 0.85)
                stripe:SetPoint("TOPLEFT",    body, "TOPLEFT",    3, -3)
                stripe:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 3,  3)
                stripe:SetWidth(3)

                if not expanded then
                    body:Hide()
                end

                header:SetScript("OnClick", function()
                    PVPHUB_SETTINGS.statsSections[sectionKey] = not expanded
                    RenderStatsFor()
                end)

                table.insert(cardWidgets, header)
                table.insert(cardWidgets, body)

                local consumed = expanded and (22 + bodyHeight + 7) or (22 + 6)
                return body, consumed
            end

            local function AddRow(body, rowYPos, label, value, valueColor)
                local l = body:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                l:SetPoint("TOPLEFT", body, "TOPLEFT", 14, rowYPos)
                RegisterTrackedFont(l, 11, "", "stats")
                l:SetTextColor(0.75, 0.75, 0.75, 1)
                l:SetText(label)

                local v = body:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                -- Bounded on both sides (label's right edge <-> body's right
                -- edge) so a long value (e.g. "Most Played By" char-realm
                -- names) wraps instead of running into the label text.
                v:SetPoint("TOPRIGHT", body, "TOPRIGHT", -14, rowYPos)
                v:SetPoint("TOPLEFT", l, "TOPRIGHT", 8, 0)
                v:SetJustifyH("RIGHT")
                v:SetWordWrap(true)
                RegisterTrackedFont(v, 11, "OUTLINE", "stats")
                v:SetTextColor(unpack(valueColor or {1, 1, 1, 1}))
                v:SetText(value)

                table.insert(cardWidgets, l)
                table.insert(cardWidgets, v)
            end

            -- Row of big "hero" KPI tiles for the dashboard-style Overview —
            -- distinct from AddCard/AddRow's stacked label/value look, meant to
            -- read at a glance like a summary dashboard rather than a settings list.
            -- tiles: array of { label, value, color, sub (optional) }.
            local function AddHeroTiles(yPos, tiles)
                local containerWidth = statsScrollChild:GetWidth()
                if not containerWidth or containerWidth < 100 then containerWidth = 650 end
                local gap = 8
                local n = #tiles
                local tileWidth = (containerWidth - gap * (n - 1)) / n
                local tileHeight = 70 -- still leaves a long sub-line (char-realm names) room to wrap to 2 lines instead of overflowing sideways

                for i, tile in ipairs(tiles) do
                    local xOffset = (i - 1) * (tileWidth + gap)

                    local tileFrame = CreateFrame("Frame", nil, statsScrollChild, "BackdropTemplate")
                    tileFrame:SetSize(tileWidth, tileHeight)
                    tileFrame:SetPoint("TOPLEFT", statsScrollChild, "TOPLEFT", xOffset, yPos)
                    tileFrame:SetBackdrop({
                        bgFile   = "Interface\\Buttons\\WHITE8x8",
                        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                        tile = false, tileSize = 16, edgeSize = 8,
                        insets = {left=2, right=2, top=2, bottom=2},
                    })
                    tileFrame:SetBackdropColor(0.11, 0.09, 0.13, 0.78)
                    tileFrame:SetBackdropBorderColor(tile.color[1]*0.5, tile.color[2]*0.5, tile.color[3]*0.5, 0.6)

                    local topStripe = tileFrame:CreateTexture(nil, "BORDER")
                    topStripe:SetTexture("Interface\\Buttons\\WHITE8x8")
                    topStripe:SetVertexColor(tile.color[1], tile.color[2], tile.color[3], 0.9)
                    topStripe:SetPoint("TOPLEFT",  tileFrame, "TOPLEFT",  2, -2)
                    topStripe:SetPoint("TOPRIGHT", tileFrame, "TOPRIGHT", -2, -2)
                    topStripe:SetHeight(3)

                    local valueText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    valueText:SetPoint("TOP", tileFrame, "TOP", 0, -10)
                    RegisterTrackedFont(valueText, 18, "OUTLINE", "stats")
                    valueText:SetTextColor(unpack(tile.color))
                    valueText:SetText(tile.value)

                    local labelText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    labelText:SetPoint("TOP", valueText, "BOTTOM", 0, -3)
                    RegisterTrackedFont(labelText, 10, "", "stats")
                    labelText:SetTextColor(0.75, 0.75, 0.75, 1)
                    labelText:SetText(tile.label)

                    table.insert(cardWidgets, tileFrame)
                    table.insert(cardWidgets, topStripe)
                    table.insert(cardWidgets, valueText)
                    table.insert(cardWidgets, labelText)

                    if tile.sub then
                        local subText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                        subText:SetPoint("TOP", labelText, "BOTTOM", 0, -1)
                        -- Width + wrap so a long char-realm name wraps onto a
                        -- second line inside the tile instead of overflowing
                        -- past its edges into neighboring tiles.
                        subText:SetWidth(tileWidth - 10)
                        subText:SetWordWrap(true)
                        RegisterTrackedFont(subText, 9, "", "stats")
                        subText:SetTextColor(0.55, 0.55, 0.55, 1)
                        subText:SetText(tile.sub)
                        table.insert(cardWidgets, subText)
                    end
                end

                return tileHeight + 8
            end

            -- Row of three equal-width "progress" tiles for the season titles
            -- (Legend/Strategist/Gladiator) — same boxed look as AddHeroTiles,
            -- plus a color-banded fill bar (red <25%, orange <50%, yellow <75%,
            -- green >=75% of the required win count) so a multi-alt player can
            -- see how close the leading character is at a glance. Once earned,
            -- the tile switches to a gold "Earned!" state with the win date.
            -- Wrapped in its own gold-framed panel (background tint + glow +
            -- header label) so it reads as a featured section rather than
            -- blending into the plain KPI tile rows around it.
            local function AddTitleProgressTiles(yPos, titleData)
                local containerWidth = statsScrollChild:GetWidth()
                if not containerWidth or containerWidth < 100 then containerWidth = 650 end
                local pad        = 8
                local headerH    = 17
                local gap        = 8
                local n          = #TITLE_META
                local tileHeight = 90
                local innerWidth = containerWidth - pad * 2
                local tileWidth  = (innerWidth - gap * (n - 1)) / n
                local panelHeight = pad + headerH + tileHeight + pad

                local panel = CreateFrame("Frame", nil, statsScrollChild, "BackdropTemplate")
                panel:SetSize(containerWidth, panelHeight)
                panel:SetPoint("TOPLEFT", statsScrollChild, "TOPLEFT", 0, yPos)
                panel:SetBackdrop({
                    bgFile   = "Interface\\Buttons\\WHITE8x8",
                    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                    tile = false, tileSize = 16, edgeSize = 12,
                    insets = {left=3, right=3, top=3, bottom=3},
                })
                panel:SetBackdropColor(0.18, 0.13, 0.02, 0.55)
                panel:SetBackdropBorderColor(1, 0.82, 0, 0.55)

                local glow = panel:CreateTexture(nil, "BACKGROUND")
                glow:SetPoint("TOPLEFT",     panel, "TOPLEFT",  3, -3)
                glow:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -3, 3)
                glow:SetTexture("Interface\\Buttons\\WHITE8x8")
                glow:SetGradient("VERTICAL", CreateColor(1, 0.82, 0, 0.12), CreateColor(1, 0.82, 0, 0))

                local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                header:SetPoint("TOP", panel, "TOP", 0, -pad + 2)
                RegisterTrackedFont(header, 12, "OUTLINE", "stats")
                header:SetTextColor(1, 0.82, 0, 1)
                header:SetText("Season Titles")

                table.insert(cardWidgets, panel)
                table.insert(cardWidgets, glow)
                table.insert(cardWidgets, header)

                local function BarColor(pct)
                    if pct >= 0.75 then return 0.20, 0.80, 0.25
                    elseif pct >= 0.50 then return 0.90, 0.80, 0.10
                    elseif pct >= 0.25 then return 0.95, 0.55, 0.10
                    else return 0.85, 0.20, 0.20 end
                end

                -- Rounded "pill" bar: 2 circular end-caps + a flat middle,
                -- instead of a StatusBar + a stretched rounded-corner mask.
                -- The old window mask (rounded_mask.tga, since removed) was
                -- proportioned for large square-ish elements — its corner
                -- radius was nowhere near 50% of its own size, so stretched
                -- over a 10px-tall bar the radius shrank to sub-pixel.
                -- A CIRCLE mask kept perfectly square (capSize x capSize,
                -- never non-uniformly stretched) gives a true semicircle cap
                -- at any bar width. Returns (container, SetFill) — SetFill
                -- resizes/colors the fill live as progress changes.
                local CAP_MASK = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
                local function CreateCapsuleBar(parent, width, height)
                    local capSize = height
                    local container = CreateFrame("Frame", nil, parent)
                    container:SetSize(width, height)

                    local function MakeCap()
                        local cap = container:CreateTexture(nil, "ARTWORK")
                        cap:SetSize(capSize, capSize)
                        cap:SetTexture("Interface\\Buttons\\WHITE8x8")
                        local mask = container:CreateMaskTexture()
                        mask:SetTexture(CAP_MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
                        mask:SetAllPoints(cap)
                        cap:AddMaskTexture(mask)
                        return cap
                    end

                    local leftCap  = MakeCap()
                    local rightCap = MakeCap()
                    leftCap:SetPoint("TOPLEFT", container, "TOPLEFT", 0, 0)

                    local mid = container:CreateTexture(nil, "ARTWORK")
                    mid:SetHeight(height)
                    mid:SetTexture("Interface\\Buttons\\WHITE8x8")

                    local function SetFill(px, r, g, b, a)
                        px = math.max(0, math.min(px, width))
                        leftCap:SetVertexColor(r, g, b, a)
                        rightCap:SetVertexColor(r, g, b, a)
                        mid:SetVertexColor(r, g, b, a)
                        if px <= 0 then
                            leftCap:Hide(); rightCap:Hide(); mid:Hide()
                            return
                        end
                        leftCap:Show()
                        if px <= capSize then
                            -- Too narrow yet for two full caps + a straight
                            -- middle — show just the left cap so the bar
                            -- never looks broken at very low progress.
                            rightCap:Hide()
                            mid:Hide()
                        else
                            rightCap:Show()
                            rightCap:ClearAllPoints()
                            rightCap:SetPoint("TOPLEFT", container, "TOPLEFT", px - capSize, 0)
                            mid:ClearAllPoints()
                            mid:SetPoint("TOPLEFT", container, "TOPLEFT", capSize / 2, 0)
                            mid:SetWidth(px - capSize)
                            mid:Show()
                        end
                    end

                    return container, SetFill
                end

                for i, meta in ipairs(TITLE_META) do
                    local tp = titleData[meta.key] or { current = 0, required = 0 }
                    local xOffset = (i - 1) * (tileWidth + gap)

                    local tileFrame = CreateFrame("Frame", nil, panel, "BackdropTemplate")
                    tileFrame:SetSize(tileWidth, tileHeight)
                    tileFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", pad + xOffset, -(pad + headerH))
                    tileFrame:SetBackdrop({
                        bgFile   = "Interface\\Buttons\\WHITE8x8",
                        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                        tile = false, tileSize = 16, edgeSize = 8,
                        insets = {left=2, right=2, top=2, bottom=2},
                    })
                    tileFrame:SetBackdropColor(0.11, 0.09, 0.13, 0.78)
                    tileFrame:SetBackdropBorderColor(meta.color[1]*0.5, meta.color[2]*0.5, meta.color[3]*0.5, 0.6)

                    local topStripe = tileFrame:CreateTexture(nil, "BORDER")
                    topStripe:SetTexture("Interface\\Buttons\\WHITE8x8")
                    topStripe:SetVertexColor(meta.color[1], meta.color[2], meta.color[3], 0.9)
                    topStripe:SetPoint("TOPLEFT",  tileFrame, "TOPLEFT",  2, -2)
                    topStripe:SetPoint("TOPRIGHT", tileFrame, "TOPRIGHT", -2, -2)
                    topStripe:SetHeight(3)

                    -- "Track" checkbox — surfaces this title's progress in a
                    -- small floating overlay (PVPHUB:UpdateTitleTracker) that
                    -- can be dragged anywhere on screen, so it stays visible
                    -- outside the main window without needing it open.
                    PVPHUB_SETTINGS.trackedTitles = PVPHUB_SETTINGS.trackedTitles or {}
                    local trackCheckbox = CreateFrame("CheckButton", nil, tileFrame, "UICheckButtonTemplate")
                    trackCheckbox:SetSize(14, 14)
                    trackCheckbox:SetPoint("TOPRIGHT", tileFrame, "TOPRIGHT", -3, -7)
                    trackCheckbox:SetFrameLevel(tileFrame:GetFrameLevel() + 2)
                    trackCheckbox:SetChecked(PVPHUB_SETTINGS.trackedTitles[meta.key])
                    trackCheckbox:SetScript("OnClick", function(self)
                        PVPHUB_SETTINGS.trackedTitles[meta.key] = self:GetChecked() and true or nil
                        if PVPHUB.UpdateTitleTracker then PVPHUB:UpdateTitleTracker() end
                    end)
                    trackCheckbox:SetScript("OnEnter", function(self)
                        GameTooltip:SetOwner(self, "ANCHOR_TOP")
                        GameTooltip:ClearLines()
                        GameTooltip:AddLine("Track in floating overlay", 1, 1, 1)
                        GameTooltip:AddLine("Shows this title's progress in a small\nmovable window, even with PVP HUB closed.", 0.7, 0.7, 0.7, true)
                        GameTooltip:Show()
                    end)
                    trackCheckbox:SetScript("OnLeave", function() GameTooltip:Hide() end)

                    -- Real achievement icon once titleProgress has synced; the
                    -- bracket's generic icon is shown as a placeholder until then.
                    local iconTex = tileFrame:CreateTexture(nil, "ARTWORK")
                    iconTex:SetSize(16, 16)
                    iconTex:SetPoint("TOP", tileFrame, "TOP", 0, -9)
                    iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                    iconTex:SetTexture(tp.icon or meta.icon)

                    local nameText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    nameText:SetPoint("TOP", tileFrame, "TOP", 0, -26)
                    RegisterTrackedFont(nameText, 11, "OUTLINE", "stats")
                    nameText:SetTextColor(1, 1, 1, 1)
                    nameText:SetText(meta.name)

                    local valueText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    valueText:SetPoint("TOP", tileFrame, "TOP", 0, -40)
                    RegisterTrackedFont(valueText, 15, "OUTLINE", "stats")

                    local subText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    subText:SetPoint("TOP", tileFrame, "TOP", 0, -74)
                    subText:SetWidth(tileWidth - 12)
                    -- Wrap (not clip) long char-realm names: SetWordWrap(false)
                    -- doesn't actually clip a FontString's rendering to its set
                    -- width, so a long name would still overflow past the tile.
                    subText:SetWordWrap(true)
                    RegisterTrackedFont(subText, 9, "", "stats")
                    subText:SetTextColor(0.65, 0.65, 0.65, 1)

                    local barWidth = tileWidth - 16 -- 8px padding each side, matches the old barBG footprint

                    local trackContainer, SetTrackFill = CreateCapsuleBar(tileFrame, barWidth, 9)
                    trackContainer:SetPoint("TOPLEFT", tileFrame, "TOPLEFT", 8, -60)
                    SetTrackFill(barWidth, 0, 0, 0, 0.5) -- static, always full width, dark

                    local fillContainer, SetBarFill = CreateCapsuleBar(tileFrame, barWidth, 9)
                    fillContainer:SetPoint("TOPLEFT", tileFrame, "TOPLEFT", 8, -60)
                    fillContainer:SetFrameLevel(trackContainer:GetFrameLevel() + 1)

                    if tp.earned then
                        valueText:SetTextColor(1, 0.82, 0, 1)
                        valueText:SetText("Earned!")
                        SetBarFill(barWidth, 1, 0.82, 0, 1)
                        local who = tp.earnedChar and ColorCharName(tp.earnedChar) or ""
                        subText:SetText(who .. (tp.earnedDate and ("  " .. tp.earnedDate) or ""))
                    else
                        local required = (tp.required and tp.required > 0) and tp.required or 1
                        local current  = math.min(tp.current or 0, required)
                        local pct      = current / required
                        valueText:SetTextColor(1, 1, 1, 1)
                        valueText:SetText((tp.required and tp.required > 0)
                                           and (current .. "/" .. tp.required)
                                           or "—")
                        local cr, cg, cb = BarColor(pct)
                        SetBarFill(barWidth * pct, cr, cg, cb, 1)
                        subText:SetText(tp.closestChar and ColorCharName(tp.closestChar) or "No progress yet")
                    end

                    -- Mouseover tooltip: the requirement text (built from
                    -- TITLE_META's hardcoded template, not the flaky
                    -- GetAchievementInfo description field — see
                    -- GetTitleRequirementText) and reward. Plain text only —
                    -- no progress numbers, no earned/closest-character status
                    -- (that lives on the tile itself, not the tooltip).
                    tileFrame:EnableMouse(true)
                    tileFrame:SetScript("OnEnter", function(self)
                        GameTooltip:SetOwner(self, "ANCHOR_TOP")
                        GameTooltip:ClearLines()
                        GameTooltip:AddLine(meta.name, 1, 0.82, 0)
                        local reqText = GetTitleRequirementText(meta, tp)
                        if reqText then
                            GameTooltip:AddLine(reqText, 0.9, 0.9, 0.9, true)
                        end
                        if meta.rewardText and meta.rewardText ~= "" then
                            GameTooltip:AddLine(" ")
                            GameTooltip:AddLine("Reward: " .. meta.rewardText, 0.55, 0.80, 1, true)
                        end
                        GameTooltip:Show()
                    end)
                    tileFrame:SetScript("OnLeave", function() GameTooltip:Hide() end)

                    table.insert(cardWidgets, tileFrame)
                    table.insert(cardWidgets, topStripe)
                    table.insert(cardWidgets, trackCheckbox)
                    table.insert(cardWidgets, iconTex)
                    table.insert(cardWidgets, nameText)
                    table.insert(cardWidgets, valueText)
                    table.insert(cardWidgets, subText)
                    table.insert(cardWidgets, trackContainer)
                    table.insert(cardWidgets, fillContainer)
                end

                return panelHeight + 10
            end

            -- Row of boxed tiles — same visual language as AddHeroTiles (backdrop
            -- box, colored top stripe) but left-aligned and built for either:
            --   tile.icons = { {icon=, count=}, ... }  → a row of icons with small
            --                count badges (used for the class breakdown, where a
            --                single text string reads as a chaotic run-on list)
            --   tile.value (+ optional tile.icon)      → one icon plus word-wrapped
            --                text (used for Most Played Class/Spec)
            local function AddInfoTiles(yPos, tiles)
                local containerWidth = statsScrollChild:GetWidth()
                if not containerWidth or containerWidth < 100 then containerWidth = 650 end
                local gap = 8
                local n = #tiles
                local tileWidth = (containerWidth - gap * (n - 1)) / n
                -- Icon-row tiles (label + a line of class icons beneath it) need
                -- more vertical room than the plain label+value tiles, or the
                -- icon row spills past the bottom border. Icons wrap after 4
                -- per row, so a 5th+ icon needs an extra row of height too.
                local iconsPerRow = 4
                local maxIconRows = 0
                local hasSubLine = false
                for _, tile in ipairs(tiles) do
                    if tile.icons and #tile.icons > 0 then
                        local rows = math.ceil(#tile.icons / iconsPerRow)
                        if rows > maxIconRows then maxIconRows = rows end
                    elseif tile.icon and tile.sub then
                        hasSubLine = true
                    end
                end
                local tileHeight = 48
                if maxIconRows > 0 then
                    tileHeight = 58 + (maxIconRows - 1) * 25
                elseif hasSubLine then
                    tileHeight = 58
                end

                for i, tile in ipairs(tiles) do
                    local xOffset = (i - 1) * (tileWidth + gap)

                    local tileFrame = CreateFrame("Frame", nil, statsScrollChild, "BackdropTemplate")
                    tileFrame:SetSize(tileWidth, tileHeight)
                    tileFrame:SetPoint("TOPLEFT", statsScrollChild, "TOPLEFT", xOffset, yPos)
                    tileFrame:SetBackdrop({
                        bgFile   = "Interface\\Buttons\\WHITE8x8",
                        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                        tile = false, tileSize = 16, edgeSize = 8,
                        insets = {left=2, right=2, top=2, bottom=2},
                    })
                    tileFrame:SetBackdropColor(0.11, 0.09, 0.13, 0.78)
                    tileFrame:SetBackdropBorderColor(tile.color[1]*0.5, tile.color[2]*0.5, tile.color[3]*0.5, 0.6)

                    local topStripe = tileFrame:CreateTexture(nil, "BORDER")
                    topStripe:SetTexture("Interface\\Buttons\\WHITE8x8")
                    topStripe:SetVertexColor(tile.color[1], tile.color[2], tile.color[3], 0.9)
                    topStripe:SetPoint("TOPLEFT",  tileFrame, "TOPLEFT",  2, -2)
                    topStripe:SetPoint("TOPRIGHT", tileFrame, "TOPRIGHT", -2, -2)
                    topStripe:SetHeight(3)

                    local labelText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    labelText:SetPoint("TOPLEFT", tileFrame, "TOPLEFT", 10, -9)
                    RegisterTrackedFont(labelText, 10, "", "stats")
                    labelText:SetTextColor(0.65, 0.65, 0.65, 1)
                    labelText:SetText(tile.label)

                    table.insert(cardWidgets, tileFrame)
                    table.insert(cardWidgets, topStripe)
                    table.insert(cardWidgets, labelText)

                    if tile.icons and #tile.icons > 0 then
                        local iconSize, xCursor, yCursor = 20, 0, 0
                        for iconIdx, entry in ipairs(tile.icons) do
                            if iconIdx > 1 and (iconIdx - 1) % iconsPerRow == 0 then
                                xCursor = 0
                                yCursor = yCursor - (iconSize + 5)
                            end
                            local iconTex = tileFrame:CreateTexture(nil, "ARTWORK")
                            iconTex:SetSize(iconSize, iconSize)
                            iconTex:SetPoint("TOPLEFT", labelText, "BOTTOMLEFT", xCursor, yCursor - 4)
                            if entry.icon then
                                iconTex:SetTexture(entry.icon)
                                iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                            end
                            table.insert(cardWidgets, iconTex)

                            if entry.count and entry.count > 1 then
                                local countText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                                countText:SetPoint("BOTTOMRIGHT", iconTex, "BOTTOMRIGHT", 3, -2)
                                RegisterTrackedFont(countText, 10, "OUTLINE", "stats")
                                countText:SetTextColor(1, 0.9, 0.3, 1)
                                countText:SetShadowColor(0, 0, 0, 1)
                                countText:SetShadowOffset(1, -1)
                                countText:SetText(tostring(entry.count))
                                table.insert(cardWidgets, countText)
                            end

                            -- Invisible mouse-catcher over the icon (Textures can't
                            -- take OnEnter/OnLeave) — hover to see which characters
                            -- are that class.
                            if entry.chars and #entry.chars > 0 then
                                local hitbox = CreateFrame("Frame", nil, tileFrame)
                                hitbox:SetAllPoints(iconTex)
                                hitbox:EnableMouse(true)
                                hitbox:SetScript("OnEnter", function(self)
                                    GameTooltip:SetOwner(self, "ANCHOR_TOP")
                                    GameTooltip:SetText(entry.label or "Class", 1, 1, 1)
                                    local c = entry.color
                                    for _, memberCharKey in ipairs(entry.chars) do
                                        if c then
                                            GameTooltip:AddLine(memberCharKey, c.r, c.g, c.b)
                                        else
                                            GameTooltip:AddLine(memberCharKey, 0.85, 0.85, 0.85)
                                        end
                                    end
                                    GameTooltip:Show()
                                end)
                                hitbox:SetScript("OnLeave", function() GameTooltip:Hide() end)
                                table.insert(cardWidgets, hitbox)
                            end

                            xCursor = xCursor + iconSize + 8
                        end
                    elseif tile.icon then
                        local iconTex = tileFrame:CreateTexture(nil, "ARTWORK")
                        iconTex:SetSize(22, 22)
                        iconTex:SetPoint("TOPLEFT", labelText, "BOTTOMLEFT", 0, -4)
                        iconTex:SetTexture(tile.icon)
                        iconTex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
                        table.insert(cardWidgets, iconTex)

                        local valueText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                        if tile.sub then
                            valueText:SetPoint("TOPLEFT", iconTex, "TOPRIGHT", 6, -2)
                        else
                            valueText:SetPoint("LEFT", iconTex, "RIGHT", 6, 0)
                        end
                        valueText:SetPoint("RIGHT", tileFrame, "RIGHT", -8, 0)
                        valueText:SetJustifyH("LEFT")
                        RegisterTrackedFont(valueText, 11, "OUTLINE", "stats")
                        valueText:SetTextColor(1, 1, 1, 1)
                        valueText:SetWordWrap(true)
                        valueText:SetText(tile.value)
                        table.insert(cardWidgets, valueText)

                        if tile.sub then
                            local subText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                            subText:SetPoint("TOPLEFT", valueText, "BOTTOMLEFT", 0, -2)
                            subText:SetPoint("RIGHT",   tileFrame, "RIGHT", -8, 0)
                            subText:SetJustifyH("LEFT")
                            RegisterTrackedFont(subText, 9, "", "stats")
                            subText:SetTextColor(0.65, 0.65, 0.65, 1)
                            subText:SetWordWrap(true)
                            subText:SetText(tile.sub)
                            table.insert(cardWidgets, subText)
                        end
                    else
                        local valueText = tileFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                        valueText:SetPoint("TOPLEFT",  labelText, "BOTTOMLEFT", 0, -4)
                        valueText:SetPoint("RIGHT",    tileFrame, "RIGHT", -10, 0)
                        valueText:SetJustifyH("LEFT")
                        RegisterTrackedFont(valueText, 12, "OUTLINE", "stats")
                        valueText:SetTextColor(1, 1, 1, 1)
                        valueText:SetWordWrap(true)
                        valueText:SetText(tile.value)
                        table.insert(cardWidgets, valueText)
                    end
                end

                return tileHeight + 8
            end

            -- CharacterHasStatsData / GetStatsCharacterList / BuildSeasonOverviewData
            -- now live at file scope (near GetBracketSeasonSummary) — see the
            -- comment there. They're used here as plain upvalues.

            -- Widget-building only — takes a data table built by
            -- BuildSeasonOverviewData plus a season label, and lays out the
            -- dashboard for the live, current season.
            local function RenderSeasonOverview(overviewData, seasonLabel)
                for _, w in ipairs(cardWidgets) do
                    w:Hide()
                    w:SetParent(nil)
                end
                cardWidgets = {}
                -- Drop the font registrations belonging to the widgets we just
                -- orphaned. Without this the tracked-font table keeps a hard
                -- reference to every FontString this tab has ever created, so
                -- none of them can be collected and RefreshTrackedFonts grows
                -- unboundedly — this render runs after every recorded match
                -- while the tab is open, not just on tab switches.
                ClearTrackedFontScope("stats")

                local yPos = 0

                -- Personalized headline: "This is your Midnight Season 1, Name!"
                -- Pulls the BattleTag name (falling back to the character name,
                -- same fallback order as the Characters tab's own greeting),
                -- colored in the current character's class color.
                local battleTag   = select(2, BNGetInfo()) or ""
                local displayName = (battleTag ~= "" and string.match(battleTag, "([^#]+)")) or nil
                if not displayName or displayName == "" then
                    displayName = UnitName("player") or "Champion"
                end
                local _, playerClass = UnitClass("player")
                local nameColor    = RAID_CLASS_COLORS[playerClass] or NORMAL_FONT_COLOR
                local nameColorStr = nameColor.colorStr or "ffffffff"

                local introText = statsScrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
                introText:SetPoint("TOP", statsScrollChild, "TOP", 0, yPos)
                introText:SetJustifyH("CENTER")
                RegisterTrackedFont(introText, 14, "OUTLINE", "stats")
                introText:SetText("|cffff8800[BETA]|r This is your " .. seasonLabel .. ", |c" .. nameColorStr .. displayName .. "|r!")
                table.insert(cardWidgets, introText)
                yPos = yPos - 17

                local disclaimerText = statsScrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                disclaimerText:SetPoint("TOP", statsScrollChild, "TOP", 0, yPos)
                disclaimerText:SetWidth(600)
                disclaimerText:SetWordWrap(true)
                disclaimerText:SetJustifyH("CENTER")
                -- PVPHUB only starts recording matches once it's installed, so anyone
                -- who picked it up mid-season will be missing earlier games from this
                -- season — call that out here rather than let the numbers look "wrong".
                disclaimerText:SetText("Note: PVPHUB only tracks matches played since it was installed — if you installed mid-season, earlier games this season won't be included.")
                disclaimerText:SetTextColor(0.6, 0.6, 0.6, 1)
                table.insert(cardWidgets, disclaimerText)
                yPos = yPos - 27

                -- Season title progress — one row of three equal-width tiles
                -- (Legend/Strategist/Gladiator), placed first and set apart in
                -- its own gold-framed panel so it reads as the featured section
                -- rather than just another row of KPI tiles. Shows the earning
                -- character + date once earned; otherwise the account's closest
                -- character and a color-banded fill bar.
                do
                    local consumed = AddTitleProgressTiles(yPos, overviewData.titleProgress)
                    yPos = yPos - consumed
                end

                -- Hero KPI tile row — the dashboard's headline numbers -------------
                do
                    local winPct = overviewData.totalGames > 0 and (overviewData.totalWon / overviewData.totalGames * 100) or 0
                    local consumed = AddHeroTiles(yPos, {
                        { label = "Total Games Played", value = tostring(overviewData.totalGames),
                          color = {0.35, 0.70, 1.00} },
                        { label = "Combined Win Rate",  value = string.format("%.0f%%", winPct),
                          sub = string.format("%d - %d", overviewData.totalWon, overviewData.totalLost),
                          color = {0.40, 0.85, 0.50} },
                        { label = "Highest Rating",      value = overviewData.bestRatingChar and tostring(overviewData.bestRating) or "—",
                          sub = overviewData.bestRatingChar and (ColorCharName(overviewData.bestRatingChar) .. " — " .. overviewData.bestRatingBracket) or nil,
                          color = {1.00, 0.82, 0.20} },
                        { label = "Characters Tracked", value = tostring(overviewData.charCount),
                          color = {0.75, 0.55, 1.00} },
                    })
                    yPos = yPos - consumed
                end

                -- Roster composition tiles — same boxed look as the hero tiles
                -- above, always visible (no card chrome, no collapse) so it reads
                -- at a glance alongside the headline numbers.
                do
                    local consumed = AddInfoTiles(yPos, {
                        { label = "Class Breakdown",   icons = overviewData.classBreakdownIcons, color = {0.55, 0.35, 0.85} },
                        { label = "Most Played Class", value = overviewData.mostPlayedClassStr,  sub = overviewData.mostPlayedClassSub,  icon = overviewData.mostPlayedClassIcon, color = {0.85, 0.55, 0.25} },
                        { label = "Most Played Spec",  value = overviewData.mostPlayedSpecStr,   sub = overviewData.mostPlayedSpecSub,   icon = overviewData.mostPlayedSpecIcon,  color = {0.35, 0.75, 0.75} },
                        { label = "Favourite Bracket", value = overviewData.favoriteBracketStr,  sub = overviewData.favoriteBracketSub,  icon = overviewData.favoriteBracketIcon, color = {0.85, 0.20, 0.30} },
                    })
                    yPos = yPos - consumed
                end

                -- Per-bracket totals card ------------------------------------------
                for _, meta in ipairs(BRACKET_META) do
                    local bt = overviewData.bracketTotals[meta.key]
                    if bt and bt.played > 0 then
                        local winPct = bt.played > 0 and (bt.won / bt.played * 100) or 0
                        local body, consumed = AddCard(yPos, meta.label .. " (All Characters)", meta.color, meta.icon, CardHeight(3), "roster_bracket_" .. meta.key)
                        AddRow(body, -6,  "Games Played",    tostring(bt.played))
                        AddRow(body, -22, "Combined Record", string.format("%d - %d  (%.0f%%)", bt.won, bt.lost, winPct))
                        AddRow(body, -38, "Most Played By",  bt.mostPlayedChar and (ColorCharName(bt.mostPlayedChar) .. "  (" .. bt.mostPlayedGames .. " games)") or "—")
                        yPos = yPos - consumed
                    end
                end

                if overviewData.totalGames == 0 then
                    local msg = statsScrollChild:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    msg:SetPoint("TOPLEFT", statsScrollChild, "TOPLEFT", 4, yPos - 10)
                    msg:SetText("No rated PvP games recorded this season on any tracked character yet.")
                    msg:SetTextColor(0.6, 0.6, 0.6, 1)
                    table.insert(cardWidgets, msg)
                    yPos = yPos - 30
                end

                statsScrollChild:SetHeight(math.max(200, math.abs(yPos) + 20))
            end

            -- Always renders live, current-season data.
            RenderStatsFor = function()
                local rawSeason  = (C_PvP and C_PvP.GetUIDisplaySeason and C_PvP.GetUIDisplaySeason()) or 0
                local seasonName = GetSeasonDisplayName(rawSeason) or "this season"
                local charList   = GetStatsCharacterList()
                RenderSeasonOverview(BuildSeasonOverviewData(charList), seasonName)
            end
            f.RenderStatsFor = RenderStatsFor

            RenderStatsFor()

            end) -- end buildOk pcall

            if buildOk then
                f.statsFrame = statsContainer
            else
                print("|cffff0000[PVPHUB Error]|r Failed to build Stats tab: " .. tostring(buildErr))
                statsContainer:Hide()
                statsContainer:SetParent(nil)
            end
        end

        -- Function to update greeting layout to prevent collision with top buttons and headers
        function f:UpdateGreetingLayout()
            -- Count visible columns to determine header density and window width
            local visibleColumnCount = 0
            for _, header in ipairs(COLUMN_HEADERS) do
                if PVPHUB_SETTINGS.visibleColumns[header.key] then
                    visibleColumnCount = visibleColumnCount + 1
                end
            end

            -- Dynamic font size: scale with user's data font size setting
            local baseFontSize = 12
            local fontSize = baseFontSize + 4  -- Slightly larger than data rows, not a huge headline
            if visibleColumnCount >= 9 then
                fontSize = baseFontSize + 2
            elseif visibleColumnCount >= 7 then
                fontSize = baseFontSize + 3
            end
            
            -- Apply dynamic font size with stronger shadow for headline effect
            local greetingFontPath = PVPHUB_ResolveFontPath()
            local ok, result = pcall(function() return self.greeting:SetFont(greetingFontPath, fontSize, "OUTLINE") end)
            if not (ok and result) then
                self.greeting:SetFont("Fonts\\FRIZQT__.TTF", fontSize, "OUTLINE")
            end
            self.greeting:SetShadowColor(0, 0, 0, 1) -- Strong shadow
            self.greeting:SetShadowOffset(2, -2) -- Prominent shadow offset
            
            -- Placed in the toolbar row, between List/Cards and the search
            -- (modules/cards.lua, Cards.LayoutToolbar)
            if PVPHUB.Cards and PVPHUB.Cards.LayoutToolbar then
                PVPHUB.Cards.LayoutToolbar(self)
            end
            self.titleLine:SetSize(1, 3)   -- not shown in the toolbar row
            
            self.titleLine:ClearAllPoints()
            self.titleLine:SetPoint("TOP", self.greeting, "BOTTOM", 0, -2)
        end
        
        -- Initial greeting layout
        f:UpdateGreetingLayout()
        if PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.hideWelcomeMessage then
            f.greeting:Hide()
            f.titleLine:Hide()
        end

        local dropdown = CreateFrame("Frame", "PVPHUBSortDropdown", f, "UIDropDownMenuTemplate")
        -- At the right end of the toolbar row under the tabs; placed by
        -- Cards.LayoutToolbar (modules/cards.lua)
        dropdown:SetPoint("TOPRIGHT", f, "TOPRIGHT", -43, -50)
        UIDropDownMenu_SetWidth(dropdown, 120)
        ApplyModernDropdownStyling(dropdown)
        -- Set dropdown text to the current sort option, always prefixed with 'Sort: '
        local sortDisplayNames = {
            highestRating = "Highest Rating",
            character = "Name",
            honor = "Honor",
            conquest = "Conquest",
            bloodstones = "Heliotrope",
            bloodytokens = "Tokens",
            rating2v2 = "2v2 Rating",
            rating3v3 = "3v3 Rating",
            ratingShuffle = "Shuffle Rating",
            ratingBlitz = "Blitz Rating",
            ratingRBG = "RBG Rating",
            custom = "Custom Order",
        }
        UIDropDownMenu_SetText(dropdown, "Sort: " .. (sortDisplayNames[PVPHUB_SETTINGS.sortKey or "highestRating"] or "Sort by"))

        -- Sorts the character list by key. ascending == nil picks the natural
        -- direction: names A-Z, everything else highest first. Used by the
        -- Sort dropdown and by clicking a column header.
        function f:ApplySort(key, ascending)
            if ascending == nil then ascending = (key == "character") end
            PVPHUB_SETTINGS.sortKey = key
            PVPHUB_SETTINGS.sortAscending = ascending
            PVPHUB.sortKey = key
            UIDropDownMenu_SetText(dropdown, "Sort: " .. (sortDisplayNames[key] or key or ""))
            -- Only update content if we're NOT in settings tab
            if f.currentTab == "characters" and PVPHUB.window and PVPHUB.window.UpdateContent then
                PVPHUB.window:UpdateContent()
            end
        end

        local SORT_OPTIONS = {
            { text = "Highest Rating",      value = "highestRating",      icon = nil },
            { text = "Name",                value = "character",          icon = nil },
            { text = "Honor",               value = "honor",              icon = "1455894" },
            { text = "Conquest",            value = "conquest",           icon = "1523630" },
            { text = "Heliotrope",          value = "bloodstones",        icon = "134128" },
            { text = "Tokens",              value = "bloodytokens",       icon = "4638431" },
            { text = "2v2 Rating",          value = "rating2v2",          icon = "Interface\\Icons\\achievement_arena_2v2_1" },
            { text = "3v3 Rating",          value = "rating3v3",          icon = "Interface\\Icons\\achievement_arena_3v3_1" },
            { text = "Shuffle Rating",      value = "ratingShuffle",      icon = "Interface\\Icons\\ability_dualwield" },
            { text = "Blitz Rating",        value = "ratingBlitz",        icon = "Interface\\Icons\\achievement_bg_killxenemies_generalsroom" },
            { text = "RBG Rating",          value = "ratingRBG",          icon = "Interface\\Icons\\achievement_pvp_a_15" },
            -- Your own order, set by dragging characters in the card view
            { text = "Custom Order",        value = "custom",             icon = nil },
        }
        PVPHUB.AttachModernMenu(dropdown, function(_, root)
            root:CreateTitle("Sort by")
            for _, option in ipairs(SORT_OPTIONS) do
                root:CreateRadio(PVPHUB.MenuText(option.text, option.icon),
                    function() return (PVPHUB_SETTINGS.sortKey or "highestRating") == option.value end,
                    function() f:ApplySort(option.value) end)
            end
        end)

        -- New group: a "+" in the toolbar row next to the Groups switch,
        -- while groups are on; placed by Cards.LayoutToolbar
        local manageGroupsBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        manageGroupsBtn:SetSize(24, 24)
        manageGroupsBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -54)
        manageGroupsBtn:SetText("+")
        if PVPHUB.UI then PVPHUB.UI.SkinToolButton(manageGroupsBtn) end
        f.manageGroupsBtn = manageGroupsBtn
        
        -- Initially hide the button if grouping is not enabled
        if not (PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled) then
            manageGroupsBtn:Hide()
        end
        
        manageGroupsBtn:SetScript("OnClick", function()
            PVPHUB.ShowDialog("PVPHUB_CREATE_GROUP")
        end)
        manageGroupsBtn:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:SetText("Create New Group", 1, 1, 1)
            GameTooltip:AddLine("Organize your characters into groups", 0.7, 0.7, 0.7, true)
            GameTooltip:AddLine("|cffFFD700Right-click groups to rename/delete|r", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
        end)
        manageGroupsBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

        -- List/Cards toggle, right-aligned on the same row (modules/cards.lua)
        if PVPHUB.Cards then PVPHUB.Cards.CreateToggle(f) end

        -- Streamer Mode Toggle Button
        local compactToggleBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        compactToggleBtn:SetSize(90, 18)
        compactToggleBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -145, 19)
        compactToggleBtn:SetText("Streamer Mode")
        compactToggleBtn:GetFontString():SetFont("Fonts\\ARIALN.TTF", 10)
        if PVPHUB.UI then PVPHUB.UI.SkinButton(compactToggleBtn) end

        -- Store reference for theme updates
        f.compactToggleBtn = compactToggleBtn

        -- Respect the Disable Streamer Mode setting
        if PVPHUB_SETTINGS.disableStreamerMode then
            compactToggleBtn:Hide()
        end

        compactToggleBtn:SetScript("OnClick", function()
            -- Show compact window without hiding main window
            PVPHUB:CreateCompactWindow()
            
            -- Create smooth blinking border highlight effect using Blizzard's animation system
            if PVPHUB.compactWindow then
                -- Create a temporary border overlay frame for highlighting (even when background is hidden)
                if not PVPHUB.compactWindow.highlightBorder then
                    PVPHUB.compactWindow.highlightBorder = CreateFrame("Frame", nil, PVPHUB.compactWindow, "BackdropTemplate")
                    PVPHUB.compactWindow.highlightBorder:SetAllPoints(PVPHUB.compactWindow)
                    PVPHUB.compactWindow.highlightBorder:SetFrameLevel(PVPHUB.compactWindow:GetFrameLevel() + 100)
                    PVPHUB.compactWindow.highlightBorder:SetBackdrop({
                        edgeFile = "Interface\\Buttons\\WHITE8x8",
                        edgeSize = 3,
                    })
                    PVPHUB.compactWindow.highlightBorder:SetBackdropBorderColor(0, 1, 1, 1) -- Cyan color
                    
                    -- Create animation group for smooth pulsing
                    local ag = PVPHUB.compactWindow.highlightBorder:CreateAnimationGroup()
                    
                    -- Fade in
                    local fadeIn = ag:CreateAnimation("Alpha")
                    fadeIn:SetFromAlpha(0)
                    fadeIn:SetToAlpha(1)
                    fadeIn:SetDuration(0.2)
                    fadeIn:SetOrder(1)
                    
                    -- Fade out
                    local fadeOut = ag:CreateAnimation("Alpha")
                    fadeOut:SetFromAlpha(1)
                    fadeOut:SetToAlpha(0)
                    fadeOut:SetDuration(0.2)
                    fadeOut:SetOrder(2)
                    
                    -- Set to loop 3 times
                    ag:SetLooping("REPEAT")
                    ag:SetScript("OnLoop", function(self, loopState)
                        if not self.loopCount then self.loopCount = 0 end
                        self.loopCount = self.loopCount + 1
                        if self.loopCount >= 3 then
                            self:Stop()
                            PVPHUB.compactWindow.highlightBorder:Hide()
                            self.loopCount = 0
                        end
                    end)
                    
                    PVPHUB.compactWindow.highlightBorder.animGroup = ag
                    PVPHUB.compactWindow.highlightBorder:Hide()
                end
                
                -- Show border and play animation
                PVPHUB.compactWindow.highlightBorder:Show()
                PVPHUB.compactWindow.highlightBorder:SetAlpha(0)
                if PVPHUB.compactWindow.highlightBorder.animGroup.loopCount then
                    PVPHUB.compactWindow.highlightBorder.animGroup.loopCount = 0
                end
                PVPHUB.compactWindow.highlightBorder.animGroup:Play()
            end
        end)
        compactToggleBtn:SetScript("OnEnter", function(self)
            if self.bg then
                local c = UI_CONSTANTS.COLORS
                self.bg:SetVertexColor(c.WINDOW_BG[1] * 2.5, c.WINDOW_BG[2] * 2.5, c.WINDOW_BG[3] * 2.8, 0.95)
            end
            if self.border then
                local c = UI_CONSTANTS.COLORS
                self.border:SetVertexColor(c.WINDOW_BORDER[1] * 1.6, c.WINDOW_BORDER[2] * 1.6, c.WINDOW_BORDER[3] * 1.6, 1)
            end
            GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
            GameTooltip:SetText("Switch to Streamer Mode", 1, 1, 1)
            GameTooltip:AddLine("Opens a streamlined window perfect for streaming", 0.7, 0.7, 0.7, true)
            GameTooltip:Show()
        end)
        compactToggleBtn:SetScript("OnLeave", function(self)
            if self.bg and self.modernStyling then
                self.bg:SetVertexColor(unpack(self.modernStyling.bgColor))
            end
            if self.border and self.modernStyling then
                self.border:SetVertexColor(unpack(self.modernStyling.borderColor))
            end
            GameTooltip:Hide()
        end)

        -- The "Start Fresh for New Season" button used to sit here, beside
        -- Streamer Mode. It existed because a season change left every
        -- character showing last season's numbers, and clearing them by hand
        -- was the only way to get a clean slate.
        --
        -- That reason is gone: a season change no longer deletes anything, and
        -- last season's values are filtered at display time instead
        -- (IsSeasonDataCurrent / IsCharacterStaleThisSeason), resolving
        -- themselves as each character logs in. What remained was a
        -- irreversible, roster-wide delete sitting one misclick away in the
        -- main window — with no upside left. "Reset All Data" under
        -- Settings > Advanced still exists for a deliberate full wipe.

        -- Use saved window scale or default to 1.0
        PVPHUB_SETTINGS.windowScale = PVPHUB_SETTINGS.windowScale or 1.0
        f.currentScale = PVPHUB_SETTINGS.windowScale
        
        -- Simple scale slider using proven approach (like RaidFrameSettings)
        local scaleSlider = CreateFrame("Slider", nil, f, "MinimalSliderTemplate")
        scaleSlider:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -20, 20)
        scaleSlider:SetSize(100, 12)
        scaleSlider:SetMinMaxValues(0.90, 1.50)
        scaleSlider:SetValue(f.currentScale)
        scaleSlider:SetValueStep(0.01)
        scaleSlider:SetObeyStepOnDrag(true)
        
        -- Scale label (hidden by default, shows on hover)
        local scaleLabel = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        scaleLabel:SetPoint("BOTTOM", scaleSlider, "TOP", 0, 2)
        scaleLabel:SetText(string.format("Scale: %d%%", f.currentScale * 100))
        RegisterTrackedFont(scaleLabel, 9, "OUTLINE")
        scaleLabel:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))
        scaleLabel:Hide() -- Hide by default
        
        -- Handle value changes (similar to RaidFrameSettings approach)
        -- NOTE: SetScale is applied on MouseUp, not OnValueChanged — the slider lives
        -- inside f itself, so rescaling the parent mid-drag shifts the slider under
        -- the cursor and causes a feedback glitch (same issue as compact toolbar).
        scaleSlider:SetScript("OnValueChanged", function(self, value)
            if not value then return end
            PVPHUB_SETTINGS.windowScale = value
            f.currentScale = value
            scaleLabel:SetText(string.format("Scale: %d%%", value * 100))
            if self:IsMouseOver() or self.isDragging then
                scaleLabel:Show()
            end
        end)
        
        -- Track dragging state for real-time label display
        scaleSlider:SetScript("OnMouseDown", function(self, button)
            if button == "LeftButton" then
                self.isDragging = true
                scaleLabel:Show()
                GameTooltip:Hide()
                -- Lock out window dragging so the parent frame doesn't start moving
                -- while we're adjusting the slider value.
                f:StopMovingOrSizing()
                f:SetMovable(false)
            end
        end)
        
        scaleSlider:SetScript("OnMouseUp", function(self, button)
            if button == "LeftButton" then
                self.isDragging = false
                -- Re-enable window dragging and apply the new scale.
                f:SetMovable(true)
                f:SetScale(PVPHUB_SETTINGS.windowScale)
                if not self:IsMouseOver() then
                    scaleLabel:Hide()
                end
            end
        end)
        
        -- Tooltip and label visibility
        scaleSlider:SetScript("OnEnter", function(self)
            scaleLabel:Show() -- Show label on hover
            -- Only show tooltip if not currently dragging
            if not self.isDragging then
                GameTooltip:SetOwner(self, "ANCHOR_CURSOR")
                GameTooltip:SetText("Window Scale", 1, 1, 1)
                GameTooltip:AddLine("Drag to adjust window size", 0.7, 0.7, 0.7, true)
                GameTooltip:AddLine(string.format("Current: %d%% (Range: 90%% - 150%%)", self:GetValue() * 100), 0.7, 0.7, 0.7, true)
                GameTooltip:Show()
            end
        end)
        
        scaleSlider:SetScript("OnLeave", function(self)
            -- Only hide label if not currently dragging
            if not self.isDragging then
                scaleLabel:Hide()
            end
            GameTooltip:Hide()
        end)
        
        -- Store references for theme updates
        f.scaleSlider = scaleSlider
        f.scaleLabel = scaleLabel
        if PVPHUB.UI then PVPHUB.UI.SkinSlider(scaleSlider) end
        
        -- Apply saved scale
        f:SetScale(f.currentScale)

        -- Column Visibility Dropdown
        local columnDropdown = CreateFrame("Frame", "PVPHUBColumnDropdown", f, "UIDropDownMenuTemplate")
        -- In the toolbar row left of Sort, list view only; placed by
        -- Cards.LayoutToolbar (modules/cards.lua)
        columnDropdown:SetPoint("TOPRIGHT", f, "TOPRIGHT", -333, -50)
        UIDropDownMenu_SetWidth(columnDropdown, 70)
        UIDropDownMenu_SetText(columnDropdown, "Columns")
        ApplyModernDropdownStyling(columnDropdown)

        local COLUMN_OPTIONS = {
            { text = "Honor",          value = "honor",         icon = "1455894" },
            { text = "Conquest",       value = "conquest",      icon = "1523630" },
            { text = "Heliotrope",     value = "bloodstones",   icon = "134128" },
            { text = "Tokens",         value = "bloodytokens",  icon = "4638431" },
            { text = "2v2 Rating",     value = "rating2v2",     icon = "Interface\\Icons\\achievement_arena_2v2_1" },
            { text = "3v3 Rating",     value = "rating3v3",     icon = "Interface\\Icons\\achievement_arena_3v3_1" },
            { text = "Shuffle Rating", value = "ratingShuffle", icon = "Interface\\Icons\\ability_dualwield" },
            { text = "Blitz Rating",   value = "ratingBlitz",   icon = "Interface\\Icons\\achievement_bg_killxenemies_generalsroom" },
            { text = "RBG Rating",     value = "ratingRBG",     icon = "Interface\\Icons\\achievement_pvp_a_15" },
        }
        PVPHUB.AttachModernMenu(columnDropdown, function(_, root)
            root:CreateTitle("Show columns")
            for _, column in ipairs(COLUMN_OPTIONS) do
                root:CreateCheckbox(PVPHUB.MenuText(column.text, column.icon),
                    function() return PVPHUB_SETTINGS.visibleColumns[column.value] end,
                    function()
                        PVPHUB_SETTINGS.visibleColumns[column.value] = not PVPHUB_SETTINGS.visibleColumns[column.value]
                        -- Only update content if we're NOT in settings tab
                        if f.currentTab == "characters" and PVPHUB.window and PVPHUB.window.UpdateContent then
                            PVPHUB.window:UpdateContent()
                        end
                        -- Keep the menu open so several columns can be toggled in a row
                        return MenuResponse and MenuResponse.Refresh
                    end)
            end
        end)

        -- Initialize headers with dynamic positioning
        local visibleHeaders = {}
        f.xOffsets = {}
        local currentOffset = 30
        local dynamicContentWidth = 0
        local fontScale = (12) / 12

        for _, header in ipairs(GetOrderedColumnHeaders()) do
            if PVPHUB_SETTINGS.visibleColumns[header.key] then
                table.insert(visibleHeaders, header)
                table.insert(f.xOffsets, currentOffset)
                local colWidth = math.ceil((header.minWidth or UI_CONSTANTS.COLUMN_WIDTHS.standard or 85) * fontScale)
                currentOffset = currentOffset + colWidth
                dynamicContentWidth = dynamicContentWidth + colWidth
            end
        end

        -- Set content frame width to use available space (with minimum)
        local minContentWidth = dynamicContentWidth + 40  -- Add minimum right padding
        f.contentFrame:SetWidth(minContentWidth)
        
        -- Calculate and set dynamic window width (add padding for UI elements, allow expanding)
        local dynamicWindowWidth = math.max(minContentWidth + 80, 820) -- At least 820: room for the toolbar in the title row (modules/cards.lua)
        f:SetWidth(dynamicWindowWidth)
        
        -- Update greeting layout after initial width is set
        f:UpdateGreetingLayout()

        -- Initialize empty headers array (headers will be created when switching to characters tab)
        f.headers = {}

        -- fontStrings: all text objects built by UpdateContent.
        -- ApplyFont loops this table and calls SetFont — no rebuild needed for font changes.
        f.fontStrings = {}

        function f:ApplyFont()
            local path = PVPHUB_ResolveFontPath()
            PVPHUB.currentFontPath = path
            -- Update the shared named font so any future FontStrings using
            -- "PVPHUBDataFont" as template pick up the change automatically.
            PVPHUB.dataFont:SetFont(path, 12, "OUTLINE")
            for _, fs in ipairs(self.fontStrings) do
                if fs and fs.SetFont then
                    SafeSetFont(fs, path, 12, "OUTLINE")
                end
            end
        end

        -- Right-click menu for a character (Blizzard's MenuUtil, see
        -- AttachModernMenu). Shared by the list rows and the cards.
        function f:ShowCharacterMenu(owner, charKey)
            if not PVPHUB_SETTINGS.mainWindow then
                PVPHUB_SETTINGS.mainWindow = {}
            end
            local isCurrentlyPinned = (PVPHUB_SETTINGS.mainWindow.pinnedCharacter == charKey)

            MenuUtil.CreateContextMenu(owner, function(_, root)
                root:CreateTitle(charKey:match("^([^%-]+)") or charKey)

                if isCurrentlyPinned then
                    root:CreateButton(PVPHUB.MenuText("Unpin from Top", "Interface\\Buttons\\UI-GroupLoot-Pass-Up"), function()
                        PVPHUB_SETTINGS.mainWindow.pinnedCharacter = nil
                        f:UpdateContent()
                    end)
                else
                    root:CreateButton(PVPHUB.MenuText("Pin to Top", "Interface\\Minimap\\UI-Minimap-ZoomInButton-Up"), function()
                        PVPHUB_SETTINGS.mainWindow.pinnedCharacter = charKey
                        f:UpdateContent()
                    end)
                end

                -- Move to Group submenu (if grouping enabled)
                if PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled and PVPHUB_SETTINGS.characterGroups.groups then
                    local groupsMenu = root:CreateButton(PVPHUB.MenuText("Move to Group", "Interface\\Icons\\INV_Misc_GroupLooking"))
                    for i, group in ipairs(PVPHUB_SETTINGS.characterGroups.groups) do
                        groupsMenu:CreateRadio(group.name,
                            function() return GetCharacterGroup(charKey) == i end,
                            function()
                                MoveCharacterToGroup(charKey, i)
                                f:UpdateContent()
                                PVPHubPrint("|cff00ff00[PVPHUB]|r Moved character to group '" .. group.name .. "'")
                            end)
                    end
                end

                root:CreateDivider()
                local hasNote = PVPHUB_DB[charKey] and PVPHUB_DB[charKey].note
                root:CreateButton(PVPHUB.MenuText(hasNote and "Edit Note" or "Add Note", "Interface\\Icons\\INV_Inscription_Parchment"), function()
                    -- Character goes in as the data argument so
                    -- the dialog's OnShow already has it.
                    PVPHUB.ShowDialog("PVPHUB_EDIT_NOTE", nil, nil, charKey)
                end)

                root:CreateDivider()
                root:CreateButton(PVPHUB.MenuText("Hide Character", "Interface\\Buttons\\UI-GuildButton-MOTD-Disabled"), function()
                    HideCharacter(charKey)
                end)
                root:CreateButton(PVPHUB.MenuText("|cffff4040Delete Character|r", "Interface\\Buttons\\UI-GroupLoot-Pass-Down"), function()
                    PVPHUB._deleteCharCtx = charKey
                    PVPHUB.Dialogs["PVPHUB_DELETE_CHARACTER"].text = "Are you sure you want to permanently delete all data for |cff4da6ff" .. charKey .. "|r?\n\nThis action cannot be undone!"
                    PVPHUB.ShowDialog("PVPHUB_DELETE_CHARACTER")
                end)
                root:CreateButton(PVPHUB.MenuText("Manage Hidden Characters", "Interface\\Buttons\\UI-GuildButton-PublicNote-Up"), function()
                    ShowHiddenCharactersWindow()
                end)
            end)
        end

        function f:UpdateContent()
            -- Resolve font from DB each time rows are built.
            local currentFont = PVPHUB_ResolveFontPath()
            PVPHUB.currentFontPath = currentFont
            -- Reset fontStrings so ApplyFont only touches live objects.
            f.fontStrings = {}

            -- Clear tracked row frames (Frames, FontStrings, Textures)
            for _, element in ipairs({f.rows, f.rowBackgrounds}) do
                if element then
                    for _, item in ipairs(element) do
                        if item.Hide then item:Hide() end
                        if item.SetParent then item:SetParent(nil) end
                    end
                end
            end
            f.rows = {}
            f.rowBackgrounds = {}

            -- Detach child Frames (cardFrames, backgroundBtns, groupHeaders, etc.).
            -- The card view's pooled container is kept (_pvpKeep, see modules/cards.lua).
            local children = {f.contentFrame:GetChildren()}
            for _, child in ipairs(children) do
                if not child._pvpKeep then
                    if child.Hide then child:Hide() end
                    if child.SetParent then child:SetParent(nil) end
                end
            end

            -- Hide orphaned regions (FontStrings / Textures) directly on contentFrame.
            -- GetChildren() only returns Frames; regions created via CreateFontString /
            -- CreateTexture are NOT returned and accumulate across UpdateContent calls.
            -- Hiding them here prevents invisible stale text rendering under new rows.
            local regions = {f.contentFrame:GetRegions()}
            for _, region in ipairs(regions) do
                if region.Hide then region:Hide() end
            end

            -- Recreate headers dynamically. Header labels embed inline icon
            -- markup (|T...|t) in their text — clearing the text BEFORE
            -- reparenting (rather than just Hide()+SetParent(nil)) makes sure
            -- those inline icon glyphs get torn down while the FontString
            -- still has valid context, instead of potentially leaving a
            -- residual icon/text fragment visible under the next render.
            -- This is what showed up as old header text bleeding through new
            -- header text once column reordering made headers actually
            -- change between renders (a plain toggle/sort refresh redraws
            -- the same text, so this never became visible before).
            if f.headers then
                for _, h in ipairs(f.headers) do
                    h:Hide()
                    if h.SetText then h:SetText("") end
                    h:SetParent(nil)
                end
            end
            f.headers = {}

            -- Extra safety sweep, same as SwitchTab's: hides ANY widget
            -- tagged _pvpHeaderWidget regardless of whether it was correctly
            -- present in the f.headers array just cleared above, plus clears
            -- any in-flight column-drag ghost/state so a refresh mid-drag
            -- can't leave stale visuals behind.
            for _, region in ipairs({ f:GetRegions() }) do
                if region._pvpHeaderWidget then
                    region:Hide()
                    if region.SetText then region:SetText("") end
                end
            end
            for _, child in ipairs({ f:GetChildren() }) do
                if child._pvpHeaderWidget then child:Hide() end
            end
            PVPHUB._draggingColumnKey = nil
            if PVPHUB._columnDragGhost then PVPHUB._columnDragGhost:End() end
            PVPHUB._draggingGroupIndex = nil
            if PVPHUB._groupDragGhost then PVPHUB._groupDragGhost:End() end
            
            -- Create dynamic headers and calculate offsets
            local visibleHeaders = {}
            f.xOffsets = {}
            local currentOffset = 20
            local dynamicContentWidth = 0
            local fontScale = (12) / 12

            for _, header in ipairs(GetOrderedColumnHeaders()) do
                if PVPHUB_SETTINGS.visibleColumns[header.key] then
                    table.insert(visibleHeaders, header)
                    table.insert(f.xOffsets, currentOffset)
                    local colWidth = math.ceil((header.minWidth or UI_CONSTANTS.COLUMN_WIDTHS.standard or 85) * fontScale)
                    currentOffset = currentOffset + colWidth
                    dynamicContentWidth = dynamicContentWidth + colWidth
                end
            end

            -- Update content frame and window width dynamically with expandable right space
            local minContentWidth = dynamicContentWidth + 25  -- Add minimum right padding
            f.contentFrame:SetWidth(minContentWidth)
            local dynamicWindowWidth = math.max(minContentWidth + 65, 820) -- At least 820: room for the toolbar in the title row (modules/cards.lua)
            -- The card view has its own fixed size (modules/cards.lua)
            if PVPHUB.Cards and PVPHUB.Cards.IsActive() then
                dynamicWindowWidth = PVPHUB.Cards.WindowWidth(f)
            end
            if PVPHUB.Cards and math.abs(f:GetWidth() - dynamicWindowWidth) > 0.5 then
                PVPHUB.Cards.KeepTopLeft(f)
            end
            f:SetWidth(dynamicWindowWidth)
            
            -- Store the dynamic content width for use in row backgrounds
            f.dynamicRowWidth = minContentWidth
            
            -- Update greeting layout after width change
            if f.UpdateGreetingLayout then
                f:UpdateGreetingLayout()
            end

            -- Always create headers (visibility is controlled by tab switching)
            -- Create headers with modern styling
            local activeSortKey = PVPHUB_SETTINGS.sortKey or "highestRating"
            -- Left edge and width of every header column, in window units;
            -- the column drag ghost works out its drop slot from this.
            f.columnLayout = {}
            for i, header in ipairs(visibleHeaders) do
                -- Skip creating header for delete column
                if not header.hideHeader then
                    local h = f:CreateFontString(nil, "OVERLAY")
                    SafeSetFont(h, currentFont, 12, "OUTLINE")
                    table.insert(f.fontStrings, h)
                    local hXOffset = f.xOffsets[i]
                    h:SetPoint("TOPLEFT", f, "TOPLEFT", hXOffset, -62)
                    if header.key == activeSortKey then
                        h:SetTextColor(0.2, 0.85, 1, 1)
                    else
                        h:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))
                    end
                    h:SetText(header.text)
                    h._pvpHeaderWidget = true
                    table.insert(f.headers, h)

                    -- Sort arrow on the active column: a texture rather than
                    -- inline markup so it can be turned around for ascending.
                    if header.key == activeSortKey then
                        local arrow = f:CreateTexture(nil, "OVERLAY")
                        arrow:SetAtlas("auctionhouse-ui-sortarrow")
                        arrow:SetSize(10, 10)
                        arrow:SetPoint("LEFT", h, "RIGHT", 4, 0)
                        arrow:SetVertexColor(0.2, 0.85, 1, 1)
                        if PVPHUB_SETTINGS.sortAscending then
                            arrow:SetRotation(math.pi)
                        end
                        arrow._pvpHeaderWidget = true
                        table.insert(f.headers, arrow)
                        h.sortArrow = arrow
                    end

                    -- Add header separator line that matches text width
                    local headerLine = f:CreateTexture(nil, "ARTWORK")
                    headerLine:SetTexture("Interface\\Buttons\\WHITE8x8")
                    headerLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.HEADER_LINE))
                    local textWidth = h:GetStringWidth()
                    headerLine:SetSize(textWidth, 1)
                    headerLine:SetPoint("TOPLEFT", h, "BOTTOMLEFT", 0, -3)
                    headerLine._pvpHeaderWidget = true
                    table.insert(f.headers, headerLine)

                    -- Column width for this header (matches xOffsets calculation)
                    local colWidth = math.ceil((header.minWidth or UI_CONSTANTS.COLUMN_WIDTHS.standard or 85) * fontScale)
                    local column = {
                        key = header.key,
                        left = hXOffset - 20,
                        width = colWidth,
                        movable = header.key ~= "character",
                    }
                    table.insert(f.columnLayout, column)

                    -- Full-column hover highlight (header row down to scroll area bottom)
                    local hb = UI_CONSTANTS.COLORS.WINDOW_BORDER
                    local colHL = f:CreateTexture(nil, "BACKGROUND", nil, 2)
                    colHL:SetTexture("Interface\\Buttons\\WHITE8x8")
                    colHL:SetVertexColor(hb[1], hb[2], hb[3], 0.10)
                    colHL:SetPoint("TOPLEFT",     f, "TOPLEFT",   hXOffset - 20, -52)
                    colHL:SetPoint("BOTTOMRIGHT", f, "BOTTOMLEFT", hXOffset - 20 + colWidth, 60)
                    colHL:Hide()
                    colHL._pvpHeaderWidget = true
                    table.insert(f.headers, colHL)

                    -- Invisible button overlay to capture mouse hover on the header
                    local isSort = (header.key == activeSortKey)
                    local hoverBtn = CreateFrame("Button", nil, f)
                    hoverBtn:SetPoint("TOPLEFT", f, "TOPLEFT", hXOffset - 20, -52)
                    hoverBtn:SetSize(colWidth, 32)
                    hoverBtn:SetFrameLevel(f:GetFrameLevel() + 10)
                    hoverBtn:SetScript("OnEnter", function(self)
                        -- No hover highlight on other columns while one is
                        -- being dragged across them.
                        if PVPHUB._draggingColumnKey then return end
                        colHL:Show()
                        h:SetTextColor(1, 1, 1, 1)
                        headerLine:SetVertexColor(1, 1, 1, 0.6)
                        GameTooltip:SetOwner(self, "ANCHOR_TOP")
                        GameTooltip:SetText(header.text, 1, 1, 1)
                        if isSort then
                            GameTooltip:AddLine("Click to reverse the order", 0.7, 0.7, 0.7)
                        else
                            GameTooltip:AddLine("Click to sort by this column", 0.7, 0.7, 0.7)
                        end
                        if header.key ~= "character" then
                            GameTooltip:AddLine("Drag to move the column", 0.7, 0.7, 0.7)
                        end
                        GameTooltip:Show()
                    end)
                    hoverBtn:SetScript("OnLeave", function()
                        GameTooltip:Hide()
                        colHL:Hide()
                        if isSort then
                            h:SetTextColor(0.2, 0.85, 1, 1)
                        else
                            h:SetTextColor(unpack(UI_CONSTANTS.COLORS.HEADER_COLOR))
                        end
                        headerLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.HEADER_LINE))
                    end)

                    -- Click to sort by this column; clicking the active
                    -- column again reverses the direction.
                    hoverBtn:RegisterForClicks("LeftButtonUp")
                    hoverBtn:SetScript("OnClick", function()
                        -- A drag that ends over the header shouldn't also count as a click
                        if PVPHUB._columnDragEndedAt and GetTime() - PVPHUB._columnDragEndedAt < 0.3 then
                            return
                        end
                        GameTooltip:Hide()
                        if isSort then
                            f:ApplySort(header.key, not PVPHUB_SETTINGS.sortAscending)
                        else
                            f:ApplySort(header.key)
                        end
                    end)

                    -- Drag-and-drop column reordering (see GetColumnDragGhost).
                    -- "character" is the fixed identifier column and never
                    -- gets this wiring.
                    if header.key ~= "character" then
                        hoverBtn:RegisterForDrag("LeftButton")
                        hoverBtn:SetScript("OnDragStart", function()
                            PVPHUB._draggingColumnKey = header.key
                            GameTooltip:Hide()
                            colHL:Hide()
                            -- Leave a faded header where the column came from
                            h:SetAlpha(0.35)
                            headerLine:SetAlpha(0.35)
                            if h.sortArrow then h.sortArrow:SetAlpha(0.35) end
                            GetColumnDragGhost(f):Begin(column, header.text, currentFont)
                        end)
                        hoverBtn:SetScript("OnDragStop", function()
                            PVPHUB._draggingColumnKey = nil
                            PVPHUB._columnDragEndedAt = GetTime()
                            h:SetAlpha(1)
                            headerLine:SetAlpha(1)
                            if h.sortArrow then h.sortArrow:SetAlpha(1) end
                            local ghost = PVPHUB._columnDragGhost
                            if not ghost then return end
                            local fromKey, beforeKey, afterKey = ghost:End()
                            if fromKey and (beforeKey or afterKey) then
                                ReorderColumn(fromKey, beforeKey, afterKey)
                            end
                        end)
                    end

                    hoverBtn._pvpHeaderWidget = true
                    table.insert(f.headers, hoverBtn)

                    -- Hide everything initially if not in characters tab
                    if f.currentTab ~= "characters" then
                        h:Hide()
                        headerLine:Hide()
                        colHL:Hide()
                        hoverBtn:Hide()
                        if h.sortArrow then h.sortArrow:Hide() end
                    end
                end
            end

            -- Sort and prepare character data
            local sortKey = PVPHUB_SETTINGS.sortKey or "highestRating" -- Fixed: use same default as initialization
            local sorted = {}
            
            -- Helper function to check if character has any CURRENT-season
            -- ratings. Reads bracketStats — season-tagged, and cleared by
            -- both the automatic season-boundary reset and "Start Fresh" —
            -- rather than the legacy flat rating2v2/ratingShuffle/etc fields.
            -- Those flat fields are never cleared by either reset (the
            -- roster display gates on bracketStats instead, via
            -- isRatingKnown), so checking them here left "Hide Characters
            -- with No Ratings" showing characters tagged "(last season)"
            -- since their old rating numbers were technically still >0.
            -- Season-aware: every bracketStats entry carries the season it was
            -- written under, so a character whose only ratings are from last
            -- season counts as "no rating" for this filter without any of that
            -- data having to be deleted.
            local curSeason = PVPHUB_SETTINGS.lastKnownSeasonID or 0
            local function isCurrentSeasonEntry(entry)
                if type(entry) ~= "table" then return false end
                if curSeason <= 0 or entry.season == nil then return true end
                return entry.season == curSeason
            end

            local function hasAnyRating(data)
                local bs = data.bracketStats
                if not bs then return false end
                for _, meta in ipairs(BRACKET_META) do
                    local entry = bs[meta.key]
                    if entry then
                        if meta.key == "ratingShuffle" or meta.key == "ratingBlitz" then
                            for _, spec in pairs(entry) do
                                if type(spec) == "table" and (spec.rating or 0) > 0
                                   and isCurrentSeasonEntry(spec) then
                                    return true
                                end
                            end
                        elseif (entry.rating or 0) > 0 and isCurrentSeasonEntry(entry) then
                            return true
                        end
                    end
                end
                return false
            end
            
            local totalHonor, totalConquest, totalGold = 0, 0, 0
            -- Set when a character's Conquest was left out of the total purely
            -- because it predates the current season (see the loop below).
            local conquestHiddenByStale = false

            -- Display thresholds (Settings > Display) — a character below
            -- the threshold is left out of that currency's total entirely,
            -- same as a hidden character, so a pile of near-zero alts
            -- doesn't dilute the number. 0 (default) includes everyone.
            local honorThreshold    = (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.honorThreshold) or 0
            local conquestThreshold = (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.conquestThreshold) or 0
            local goldThreshold     = ((PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.goldThreshold) or 0) * 10000 -- gold -> copper

            for char, data in pairs(PVPHUB_DB) do
                if type(data) == "table" and not IsCharacterHidden(char) then
                    -- Totals cover every tracked (non-hidden) character
                    -- regardless of the "Hide Characters with No Ratings"
                    -- filter below — honor/conquest/gold aren't rating-gated,
                    -- so a character with no PvP rating this season (e.g.
                    -- freshly wiped by Start Fresh, before it's logged back
                    -- in) should still count toward the summary instead of
                    -- vanishing from it entirely.
                    if (data.honor or 0) > honorThreshold then
                        totalHonor = totalHonor + (data.honor or 0)
                    end
                    if (data.gold or 0) > goldThreshold then
                        totalGold = totalGold + (data.gold or 0)
                    end

                    -- Conquest is the one currency Blizzard actually zeroes
                    -- out at the season boundary (unlike honor/gold, which
                    -- never reset) — data.conquest is just a snapshot of
                    -- that character's wallet as of their last login, so for
                    -- a character that hasn't logged in since the season
                    -- changed, it's known to be their stale pre-reset amount,
                    -- not their real current balance. Leave it out of the
                    -- total instead of counting a number we know is wrong.
                    if IsCharacterStaleThisSeason(char) then
                        -- Remember that we suppressed something, so a total of
                        -- 0 can be shown as "unknown" rather than as a factual
                        -- zero (see conquestText below).
                        if (data.conquest or 0) > 0 then
                            conquestHiddenByStale = true
                        end
                    elseif (data.conquest or 0) > conquestThreshold then
                        totalConquest = totalConquest + (data.conquest or 0)
                    end

                    -- Filter out characters with no ratings if setting is enabled,
                    -- except the logged-in one: it's always listed (first, and
                    -- a green dot on its card), so you see who you're on
                    if PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.hideNoRatings then
                        if hasAnyRating(data) or char == GetFullName() then
                            table.insert(sorted, { char = char, data = data })
                        end
                    else
                        table.insert(sorted, { char = char, data = data })
                    end
                end
            end

            -- Warband Bank is account-wide, not per-character — add it once
            -- rather than in the per-character loop above (which would count
            -- it once per character and wildly overstate the total).
            totalGold = totalGold + (PVPHUB_SETTINGS.warbandGold or 0)

            -- Hoisted out of the comparator: table.sort calls this O(n log n)
            -- times, and UnitName/GetRealmName/concat don't change mid-sort.
            local currentPlayer = UnitName("player")
            local currentRealm = GetRealmName()
            local currentChar = currentPlayer and currentRealm and (currentPlayer .. "-" .. currentRealm) or nil
            -- Sort value of each character, worked out once up front rather
            -- than inside the comparator (which runs O(n log n) times).
            local function getDisplayedRating(ratingTable, currentSpecID)
                if type(ratingTable) == "number" then return ratingTable end
                if type(ratingTable) ~= "table" then return 0 end
                if currentSpecID and currentSpecID ~= 0 then
                    return ratingTable[currentSpecID] or 0
                end
                local max = 0
                for _, v in pairs(ratingTable) do if v > max then max = v end end
                return max
            end

            local function getHighestRating(d)
                local maxRating = 0
                local specID = d.specID or d.lastActiveSpecID
                for _, k in ipairs({"rating2v2", "rating3v3", "ratingRBG"}) do
                    local rating = d[k] or 0
                    if rating > maxRating then maxRating = rating end
                end
                -- Shuffle and Blitz: use displayed (spec-aware) rating, same as columns show
                local shuffle = getDisplayedRating(d.ratingShuffle, specID)
                if shuffle > maxRating then maxRating = shuffle end
                local blitz = getDisplayedRating(d.ratingBlitz, specID)
                if blitz > maxRating then maxRating = blitz end
                return maxRating
            end

            -- Custom Order: the order set by dragging characters in the card
            -- view (PVPHUB_SETTINGS.customOrder); characters not placed yet
            -- come last, by name
            local customIndex = {}
            if sortKey == "custom" then
                for i, key in ipairs(PVPHUB_SETTINGS.customOrder or {}) do customIndex[key] = i end
            end

            for _, entry in ipairs(sorted) do
                local d = entry.data
                entry.sortName = entry.char:lower()
                if sortKey == "custom" then
                    entry.sortValue = customIndex[entry.char] or math.huge
                elseif sortKey == "highestRating" then
                    entry.sortValue = getHighestRating(d)
                elseif sortKey == "ratingShuffle" or sortKey == "ratingBlitz" then
                    entry.sortValue = getDisplayedRating(d[sortKey], d.specID or d.lastActiveSpecID)
                else
                    entry.sortValue = tonumber(d[sortKey]) or 0
                end
            end

            -- Direction: numbers sort high-to-low and names A-Z unless the
            -- header was clicked again to reverse it (see f:ApplySort).
            local ascending = PVPHUB_SETTINGS.sortAscending and true or false
            local pinnedChar = PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.pinnedCharacter
            local groupsOn = PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled
                and PVPHUB_SETTINGS.characterGroups.groups
            table.sort(sorted, function(a, b)
                -- Custom Order is exactly what the user arranged: no
                -- logged-in or pinned character jumps to the top
                if sortKey == "custom" then
                    if a.sortValue ~= b.sortValue then return a.sortValue < b.sortValue end
                    return a.sortName < b.sortName
                end
                -- Without groups: the current character first, then the
                -- pinned one. Groups are the user's own arrangement, so
                -- inside them nothing jumps (the logged-in character has a
                -- green dot, and so does its group bar).
                if not groupsOn then
                    if currentChar then
                        if a.char == currentChar then return true end
                        if b.char == currentChar then return false end
                    end
                    if pinnedChar then
                        if a.char == pinnedChar then return true end
                        if b.char == pinnedChar then return false end
                    end
                end

                if sortKey == "character" then
                    if ascending then return a.sortName < b.sortName end
                    return a.sortName > b.sortName
                end
                if a.sortValue ~= b.sortValue then
                    if ascending then return a.sortValue < b.sortValue end
                    return a.sortValue > b.sortValue
                end
                -- Equal values: keep a stable, alphabetical order instead of
                -- whatever order pairs() happened to produce this time.
                return a.sortName < b.sortName
            end)
            
            local contentHeight = 0
            local currentChar = GetFullName()
            local dynamicRowHeight = GetDynamicRowHeight()
            local groupHeaderHeight = 30
            local groupBottomPadding = 3

            -- Check if grouping is enabled and reorganize characters
            local displayList = {} -- Will contain both group headers and character entries
            local groupingEnabled = PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.enabled
            
            if groupingEnabled and PVPHUB_SETTINGS.characterGroups.groups then
                local groups = PVPHUB_SETTINGS.characterGroups.groups
                
                -- Organize characters into groups
                local groupedChars = {}
                for i, group in ipairs(groups) do
                    groupedChars[i] = {
                        group = group,
                        characters = {}
                    }
                end
                
                -- Assign each character to their group
                for _, entry in ipairs(sorted) do
                    local groupIndex = GetCharacterGroup(entry.char)
                    table.insert(groupedChars[groupIndex].characters, entry)
                end

                -- The group bar of the logged-in character gets a green dot,
                -- so it's found even with the group collapsed
                local function HasCurrentChar(groupData)
                    for _, entry in ipairs(groupData.characters) do
                        if entry.char == currentChar then return true end
                    end
                    return false
                end
                
                -- Separate "No Group" (default) from other groups
                local defaultGroup = nil
                local otherGroups = {}
                
                for i = 1, #groupedChars do  -- Forward iteration: array order is user-defined via drag-and-drop
                    if groupedChars[i].group.isDefault then
                        defaultGroup = groupedChars[i]
                    else
                        table.insert(otherGroups, groupedChars[i])
                    end
                end
                
                -- Build display list: newest groups first (reversed order), then No Group at bottom
                for _, groupData in ipairs(otherGroups) do
                    -- Add group header entry
                    table.insert(displayList, {
                        isGroupHeader = true,
                        groupIndex = groupData.group.isDefault and 1 or nil,  -- Will need to recalculate
                        groupName = groupData.group.name,
                        groupCollapsed = groupData.group.collapsed or false,
                        groupIsDefault = groupData.group.isDefault or false,
                        characterCount = #groupData.characters,
                        hasCurrentChar = HasCurrentChar(groupData),
                        groupData = groupData.group  -- Store reference for index lookup
                    })
                    
                    -- Add characters if not collapsed
                    if not (groupData.group.collapsed) then
                        for _, entry in ipairs(groupData.characters) do
                            table.insert(displayList, entry)
                        end
                    end
                end
                
                -- Add default "No Group" at the bottom
                if defaultGroup then
                    table.insert(displayList, {
                        isGroupHeader = true,
                        groupIndex = 1,
                        groupName = defaultGroup.group.name,
                        groupCollapsed = defaultGroup.group.collapsed or false,
                        groupIsDefault = true,
                        characterCount = #defaultGroup.characters,
                        hasCurrentChar = HasCurrentChar(defaultGroup),
                        groupData = defaultGroup.group
                    })
                    
                    if not (defaultGroup.group.collapsed) then
                        for _, entry in ipairs(defaultGroup.characters) do
                            table.insert(displayList, entry)
                        end
                    end
                end
                
                -- Fix groupIndex references for non-default groups
                for i, entry in ipairs(displayList) do
                    if entry.isGroupHeader and entry.groupData then
                        -- Find actual index in PVPHUB_SETTINGS.characterGroups.groups
                        for idx, group in ipairs(PVPHUB_SETTINGS.characterGroups.groups) do
                            if group == entry.groupData then
                                entry.groupIndex = idx
                                break
                            end
                        end
                    end
                end
            else
                -- No grouping, use original sorted list
                displayList = sorted
            end

            -- Card view (List/Cards toggle, modules/cards.lua): cards take the
            -- place of the rows and the column headers. Everything below (the
            -- empty state, totals, footer) is shared with the list.
            if PVPHUB.Cards and PVPHUB.Cards.IsActive() then
                for _, h in ipairs(f.headers) do h:Hide() end
                contentHeight = PVPHUB.Cards.Render(f, displayList, sorted)
                displayList = {}
            elseif PVPHUB.Cards then
                PVPHUB.Cards.Hide(f)
                -- The toolbar's search filters the list too
                displayList = PVPHUB.Cards.FilterForSearch(displayList, sorted)
            end

            -- Check if there are any characters at all (not just visible ones)
            local hasAnyCharacters = #sorted > 0
            
            -- Show empty state message if no characters exist
            if not hasAnyCharacters then
                local emptyText = f.contentFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
                emptyText:SetPoint("CENTER", f.contentFrame, "CENTER", 0, 0)
                emptyText:SetText("Nothing to see, no rating, no characters...")
                SafeSetFont(emptyText, currentFont, 16, "")
                emptyText:SetTextColor(0.6, 0.6, 0.6, 1)
                table.insert(f.rows, emptyText)
                table.insert(f.fontStrings, emptyText)
                contentHeight = 100 -- Minimal height for empty state
            end

            -- Create character rows (now includes group headers if grouping enabled)
            local currentYOffset = 0  -- Track actual Y position
            -- Group headers in display order, for the group drag ghost
            -- (see GetGroupDragGhost).
            f.groupHeaderLayout = {}
            for _, entry in ipairs(displayList) do
                if entry.isGroupHeader then
                    -- Render group header
                    local y = -currentYOffset

                    local groupHeader = CreateFrame("Frame", nil, f.contentFrame)
                    groupHeader:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", 0, y)
                    groupHeader:SetSize(dynamicContentWidth, groupHeaderHeight)
                    table.insert(f.rows, groupHeader)
                    local layoutEntry = {
                        frame = groupHeader,
                        group = entry.groupData,
                        index = entry.groupIndex,
                        isDefault = entry.groupIsDefault,
                    }
                    table.insert(f.groupHeaderLayout, layoutEntry)
                    
                    -- Add a subtle separator line at the top of group (except first)
                    if currentYOffset > 0 then
                        local separator = groupHeader:CreateTexture(nil, "ARTWORK")
                        separator:SetPoint("TOPLEFT", groupHeader, "TOPLEFT", 8, 0)
                        separator:SetPoint("TOPRIGHT", groupHeader, "TOPRIGHT", -8, 0)
                        separator:SetHeight(1)
                        separator:SetColorTexture(0.3, 0.3, 0.3, 0.5)
                    end
                    
                    -- Collapse/Expand button
                    local collapseBtn = CreateFrame("Button", nil, groupHeader)
                    collapseBtn:SetSize(16, 16)
                    collapseBtn:SetPoint("LEFT", groupHeader, "LEFT", 8, 0)
                    local btnTexture = entry.groupCollapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up"
                    collapseBtn:SetNormalTexture(btnTexture)
                    collapseBtn:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight")
                    collapseBtn:SetScript("OnClick", function()
                        PVPHUB_SETTINGS.characterGroups.groups[entry.groupIndex].collapsed = not PVPHUB_SETTINGS.characterGroups.groups[entry.groupIndex].collapsed
                        if PVPHUB.window and PVPHUB.window.UpdateContent then
                            PVPHUB.window:UpdateContent()
                        end
                    end)
                    
                    -- Group name with better positioning
                    local groupText = groupHeader:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                    groupText:SetPoint("LEFT", collapseBtn, "RIGHT", 6, 0)
                    -- Green dot: the logged-in character is in this group
                    groupText:SetText(string.format("|cffffffff%s|r |cff888888(%d)|r%s", entry.groupName, entry.characterCount,
                        entry.hasCurrentChar and "  |TInterface\\Common\\Indicator-Green:12|t" or ""))
                    SafeSetFont(groupText, currentFont, 13, "OUTLINE")
                    table.insert(f.fontStrings, groupText)
                    
                    -- Right-click for rename/delete (except default No Group)
                    if not entry.groupIsDefault then
                        groupHeader:EnableMouse(true)
                        groupHeader:SetScript("OnMouseUp", function(self, button)
                            if button == "RightButton" then
                                MenuUtil.CreateContextMenu(self, function(_, root)
                                    root:CreateTitle(entry.groupName)
                                    root:CreateButton("Rename Group", function()
                                        PVPHUB._renameGroupCtx = { groupIndex = entry.groupIndex, groupName = entry.groupName }
                                        PVPHUB.ShowDialog("PVPHUB_RENAME_GROUP")
                                    end)
                                    root:CreateButton("|cffff4040Delete Group|r", function()
                                        PVPHUB._deleteGroupCtx = { groupIndex = entry.groupIndex }
                                        PVPHUB.Dialogs["PVPHUB_DELETE_GROUP"].text = "Delete group '" .. entry.groupName .. "'?\n\nCharacters will move to No Group."
                                        PVPHUB.ShowDialog("PVPHUB_DELETE_GROUP")
                                    end)
                                end)
                            end
                        end)

                        -- Drag-and-drop reordering (see GetGroupDragGhost).
                        -- "No Group" always stays last and isn't draggable.
                        groupHeader:RegisterForDrag("LeftButton")
                        groupHeader:SetScript("OnDragStart", function(self)
                            PVPHUB._draggingGroupIndex = entry.groupIndex
                            -- Leave a faded header where the group came from
                            self:SetAlpha(0.4)
                            local btnTex = entry.groupCollapsed
                                and "Interface\\Buttons\\UI-PlusButton-Up"
                                or  "Interface\\Buttons\\UI-MinusButton-Up"
                            GetGroupDragGhost(f):Begin(layoutEntry, btnTex,
                                string.format("|cffffffff%s|r |cff888888(%d)|r", entry.groupName, entry.characterCount),
                                currentFont)
                        end)
                        groupHeader:SetScript("OnDragStop", function(self)
                            PVPHUB._draggingGroupIndex = nil
                            self:SetAlpha(1)
                            local ghost = PVPHUB._groupDragGhost
                            if not ghost then return end
                            local fromIndex, hasTarget, beforeGroup = ghost:End()
                            if fromIndex and hasTarget then
                                ReorderGroup(fromIndex, beforeGroup)
                            end
                        end)
                    end
                    
                    currentYOffset = currentYOffset + groupHeaderHeight
                    contentHeight = contentHeight + groupHeaderHeight
                    
                    -- Add bottom padding after group header for spacing before first character
                    if not entry.groupCollapsed then
                        currentYOffset = currentYOffset + groupBottomPadding
                        contentHeight = contentHeight + groupBottomPadding
                    end
                else
                    -- Render normal character row
                    local isExpanded = (PVPHUB.expandedChar == entry.char)
                    local panelFont     = currentFont
                    local panelFontSize = math.max(10, (12) - 1)
                    -- Height: MMR row + last-updated row + realm row + buffers
                    local expandPanelH  = isExpanded and (panelFontSize * 2 + 30) or 0
                    local y = -currentYOffset
                    currentYOffset = currentYOffset + dynamicRowHeight + expandPanelH
                    contentHeight = math.max(contentHeight, currentYOffset)
                    
                    local rowIndex = math.floor(currentYOffset / dynamicRowHeight)

                -- Card-style row frame with class-colored accent strip
                local rowWidth = f.dynamicRowWidth or UI_CONSTANTS.CONTENT_WIDTH
                local rowHeight = dynamicRowHeight - 2
                local cardTotalH = rowHeight + expandPanelH
                local isCurrentChar = (entry.char == currentChar)
                local isSelectedChar = (PVPHUB.selectedChar == entry.char)
                local charClass = (entry.data and entry.data.class) and entry.data.class:upper() or "WARRIOR"
                local classColorInfo = RAID_CLASS_COLORS[charClass] or RAID_CLASS_COLORS["WARRIOR"]

                -- Determine card border and fill colors based on row state
                local cardBorderR, cardBorderG, cardBorderB, cardBorderA
                local cardFillR,   cardFillG,   cardFillB,   cardFillA
                if isSelectedChar then
                    -- Gold border + warm amber fill for the click-selected character
                    cardBorderR, cardBorderG, cardBorderB, cardBorderA = 1.0, 0.82, 0.2, 1.0
                    cardFillR,   cardFillG,   cardFillB,   cardFillA   = 0.28, 0.20, 0.02, 0.32
                elseif isCurrentChar then
                    -- Accent-colored border + class-tinted fill for the logged-in character
                    local ac = UI_CONSTANTS.COLORS.ACCENT_LINE
                    local ab = UI_CONSTANTS.COLORS.CURRENT_CHAR_BG
                    local cr, cg, cb = classColorInfo.r, classColorInfo.g, classColorInfo.b
                    cardBorderR, cardBorderG, cardBorderB, cardBorderA = ac[1], ac[2], ac[3], 0.70
                    cardFillR = ab[1] * 0.70 + cr * 0.30
                    cardFillG = ab[2] * 0.70 + cg * 0.30
                    cardFillB = ab[3] * 0.70 + cb * 0.30
                    cardFillA = 0.55
                else
                    -- Normal rows: class-color tint blended into fill and border
                    local ab = UI_CONSTANTS.COLORS.ALTERNATING_ROW_BG
                    local cr, cg, cb = classColorInfo.r, classColorInfo.g, classColorInfo.b
                    cardFillR = ab[1] * 0.70 + cr * 0.30
                    cardFillG = ab[2] * 0.70 + cg * 0.30
                    cardFillB = ab[3] * 0.70 + cb * 0.30
                    cardFillA = 0.55
                    cardBorderR = 0.25 + cr * 0.45
                    cardBorderG = 0.25 + cg * 0.45
                    cardBorderB = 0.30 + cb * 0.45
                    cardBorderA = 0.55
                end

                local cardFrame = CreateFrame("Frame", nil, f.contentFrame)
                cardFrame:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", 0, y)
                cardFrame:SetSize(rowWidth, cardTotalH)
                cardFrame:SetFrameLevel(f.contentFrame:GetFrameLevel())

                -- Fill: solid left 65%, fades to transparent over right 35%
                local solidW = math.floor(rowWidth * 0.65)
                local solidTex = cardFrame:CreateTexture(nil, "BACKGROUND")
                solidTex:SetTexture("Interface\\Buttons\\WHITE8x8")
                solidTex:SetPoint("TOPLEFT",    cardFrame, "TOPLEFT",    0, 0)
                solidTex:SetPoint("BOTTOMLEFT", cardFrame, "BOTTOMLEFT", 0, 0)
                solidTex:SetWidth(solidW)
                solidTex:SetVertexColor(cardFillR, cardFillG, cardFillB, cardFillA)

                local gradTex = cardFrame:CreateTexture(nil, "BACKGROUND")
                gradTex:SetTexture("Interface\\Buttons\\WHITE8x8")
                gradTex:SetPoint("TOPLEFT",     solidTex,  "TOPRIGHT",    0, 0)
                gradTex:SetPoint("BOTTOMRIGHT", cardFrame, "BOTTOMRIGHT", 0, 0)
                gradTex:SetGradient("HORIZONTAL",
                    CreateColor(cardFillR, cardFillG, cardFillB, cardFillA),
                    CreateColor(cardFillR, cardFillG, cardFillB, 0))

                -- Border lines: solid on left ~80%, fade to transparent on the right
                local fadeW = math.floor(rowWidth * 0.80)
                local topLine = cardFrame:CreateTexture(nil, "BORDER")
                topLine:SetTexture("Interface\\Buttons\\WHITE8x8")
                topLine:SetHeight(1)
                topLine:SetPoint("TOPLEFT",  cardFrame, "TOPLEFT",  0, 0)
                topLine:SetPoint("TOPRIGHT", cardFrame, "TOPRIGHT", 0, 0)
                topLine:SetGradient("HORIZONTAL",
                    CreateColor(cardBorderR, cardBorderG, cardBorderB, cardBorderA),
                    CreateColor(cardBorderR, cardBorderG, cardBorderB, 0))

                local botLine = cardFrame:CreateTexture(nil, "BORDER")
                botLine:SetTexture("Interface\\Buttons\\WHITE8x8")
                botLine:SetHeight(1)
                botLine:SetPoint("BOTTOMLEFT",  cardFrame, "BOTTOMLEFT",  0, 0)
                botLine:SetPoint("BOTTOMRIGHT", cardFrame, "BOTTOMRIGHT", 0, 0)
                botLine:SetGradient("HORIZONTAL",
                    CreateColor(cardBorderR, cardBorderG, cardBorderB, cardBorderA),
                    CreateColor(cardBorderR, cardBorderG, cardBorderB, 0))

                table.insert(f.rowBackgrounds, cardFrame)
                table.insert(f.rowBackgrounds, solidTex)
                table.insert(f.rowBackgrounds, gradTex)
                table.insert(f.rowBackgrounds, topLine)
                table.insert(f.rowBackgrounds, botLine)

                -- 8px class-colored accent strip on the far left edge
                local accentStrip = cardFrame:CreateTexture(nil, "OVERLAY")
                accentStrip:SetWidth(8)
                accentStrip:SetHeight(rowHeight - 2)
                accentStrip:SetPoint("TOPLEFT", cardFrame, "TOPLEFT", 1, -1)
                accentStrip:SetColorTexture(classColorInfo.r, classColorInfo.g, classColorInfo.b, 1.0)
                table.insert(f.rowBackgrounds, accentStrip)

                -- Create row data
                local data = entry.data

                -- Dim the whole row (background, icon, and every column's text
                -- all inherit a frame's alpha) when this character hasn't
                -- logged in since the last detected season change - its
                -- honor/conquest/ratings are still last season's snapshot and
                -- there's no way to refresh them without logging into it.
                local isStaleThisSeason = IsCharacterStaleThisSeason(entry.char)
                if isStaleThisSeason then
                    cardFrame:SetAlpha(0.45)
                end

                -- Class icon texture: same width and height as the accent strip, zoom-cropped to center
                local classIconTexPath = nil
                if data and data.specID then
                    local _si = GetCachedSpecInfo(data.specID)
                    classIconTexPath = _si and _si.icon
                end
                if not classIconTexPath then
                    classIconTexPath = CLASS_ICON_PATHS[charClass]
                end
                local hasClassIcon = classIconTexPath ~= nil
                if hasClassIcon then
                    local classIconTex = cardFrame:CreateTexture(nil, "OVERLAY")
                    local iconH = rowHeight - 2    -- match the accent strip height
                    local iconW = iconH             -- square: zoom fills the full height
                    classIconTex:SetWidth(iconW)
                    classIconTex:SetHeight(iconH)
                    classIconTex:SetPoint("TOPLEFT", cardFrame, "TOPLEFT", 10, -1)
                    classIconTex:SetTexture(classIconTexPath)
                    -- Full square: no cropping needed when width == height
                    classIconTex:SetTexCoord(0, 1, 0, 1)
                    table.insert(f.rowBackgrounds, classIconTex)
                end

                local coloredName = CreateCharacterName(entry, false, true)
                if isStaleThisSeason then
                    coloredName = coloredName .. " |cff888888(last season)|r"
                end

                local function coloredRating(val)
                    return string.format("%s%d|r", GetRatingColor(val), val)
                end
                
                local function coloredCurrency(val, currencyType, data)
                    return string.format("%s%s|r", GetCurrencyColor(val, currencyType, data), FormatNumber(val))
                end

                -- Conquest cell: shows wallet amount, plus a green checkmark when
                -- the character has hit their weekly cap during the current reset week.
                -- For in-progress characters, shows earned/cap instead of wallet.
                local CONQUEST_CHECK = "|TInterface\\RaidFrame\\ReadyCheck-Ready:12:12:0:0|t"
                local function coloredConquestWithCap(data)
                    local amount = data.conquest or 0

                    -- A character that hasn't logged in since the season
                    -- changed still has last season's Conquest stored, and
                    -- Conquest is the one currency Blizzard actually zeroes at
                    -- a season boundary. The summary line already leaves those
                    -- out of the total for that reason — so render them greyed
                    -- here too. Otherwise the column shows real-looking numbers
                    -- while the total underneath says 0, which reads as a bug
                    -- rather than as "these are historical".
                    local seasonStart = PVPHUB_SETTINGS and PVPHUB_SETTINGS.seasonStartTimestamp
                    if seasonStart and data.lastSeen and data.lastSeen < seasonStart then
                        return string.format("|cff777777%s|r", FormatNumber(amount))
                    end

                    local wd = data.conquestWeeklyData
                    local currentWeek = math.floor(GetServerTime() / (7 * 24 * 60 * 60))
                    if wd and wd.week == currentWeek then
                        if wd.cappedThisWeek then
                            return string.format("|cff00ff00%s|r %s", FormatNumber(amount), CONQUEST_CHECK)
                        elseif wd.weeklyEarned and wd.weeklyEarned > 0 and wd.weeklyCapAmount and wd.weeklyCapAmount > 0 then
                            return string.format("%s%s|r|cff666666/%s|r",
                                GetCurrencyColor(amount, "conquest", data),
                                FormatNumber(wd.weeklyEarned),
                                FormatNumber(wd.weeklyCapAmount))
                        end
                    end
                    return string.format("%s%s|r", GetCurrencyColor(amount, "conquest", data), FormatNumber(amount))
                end
                
                -- Unified display for any rating bracket.
                -- Handles flat numbers (2v2/3v3) and per-spec tables (Shuffle/Blitz)
                -- through the shared GetShuffleDisplayInfo path.
                local function getMultiSpecDisplay(data, charKey, bracketKey)
                    local currentRating, displaySpecID, specCount = GetShuffleDisplayInfo(data, charKey, bracketKey)
                    local display = coloredRating(currentRating)
                    -- Recent change after a match, e.g. "1843 +18"
                    local delta = PVPHUB.GetRecentRatingChange(charKey, bracketKey, displaySpecID)
                    if delta then
                        display = display .. PVPHUB.FormatRatingDelta(delta)
                    end
                    if specCount > 1 then
                        display = display .. " |TInterface\\Common\\FavoritesIcon:12|t"
                    end
                    return display
                end

                -- Returns true only when bracketStats has been written at least once for
                -- this bracket (even if the confirmed rating is 0, i.e. genuinely unrated).
                -- Returns false when the entry is nil — data was never fetched from the server.
                local function isRatingKnown(charKey, bracketKey)
                    local bs = PVPHUB_DB[charKey]
                               and PVPHUB_DB[charKey].bracketStats
                               and PVPHUB_DB[charKey].bracketStats[bracketKey]
                    return bs ~= nil
                end

                local DASH = "|cff555555—|r"

    local allValues = {
        { value = coloredName, key = "character" },
        { value = coloredCurrency(data.honor or 0, "honor", data), key = "honor" },
        { value = coloredConquestWithCap(data), key = "conquest" },
        { value = coloredCurrency(data.bloodstones or 0, "bloodstones", data), key = "bloodstones" },
        { value = coloredCurrency(data.bloodytokens or 0, "bloodytokens", data), key = "bloodytokens" },
        { value = isRatingKnown(entry.char, "rating2v2")     and getMultiSpecDisplay(data, entry.char, "rating2v2")     or DASH, key = "rating2v2" },
        { value = isRatingKnown(entry.char, "rating3v3")     and getMultiSpecDisplay(data, entry.char, "rating3v3")     or DASH, key = "rating3v3" },
        { value = isRatingKnown(entry.char, "ratingShuffle") and getMultiSpecDisplay(data, entry.char, "ratingShuffle") or DASH, key = "ratingShuffle" },
        { value = isRatingKnown(entry.char, "ratingBlitz")   and getMultiSpecDisplay(data, entry.char, "ratingBlitz")   or DASH, key = "ratingBlitz" },
        { value = isRatingKnown(entry.char, "ratingRBG")     and getMultiSpecDisplay(data, entry.char, "ratingRBG")     or DASH, key = "ratingRBG" },
    }
                
                -- Look up each value by key so row cells line up with
                -- visibleHeaders' order (which may be custom — see
                -- GetOrderedColumnHeaders) instead of assuming allValues'
                -- own fixed declaration order. Without this, dragging a
                -- header to a new position would move the label but leave
                -- the actual data in its old column.
                local valueByKey = {}
                for _, item in ipairs(allValues) do
                    valueByKey[item.key] = item.value
                end

                local values = {}
                for _, header in ipairs(visibleHeaders) do
                    table.insert(values, { value = valueByKey[header.key], key = header.key })
                end

                -- Hover highlight overlay: gradient fades out to the right like the fill.
                local hoverBG = cardFrame:CreateTexture(nil, "OVERLAY")
                hoverBG:SetTexture("Interface\\Buttons\\WHITE8x8")
                local theme = GetCurrentTheme()
                local hoverColor = theme.HOVER_BG
                hoverBG:SetGradient("HORIZONTAL",
                    CreateColor(hoverColor[1], hoverColor[2], hoverColor[3], hoverColor[4]),
                    CreateColor(hoverColor[1], hoverColor[2], hoverColor[3], 0))
                hoverBG:SetAllPoints(cardFrame)
                hoverBG:Hide()
                table.insert(f.rowBackgrounds, hoverBG)

                -- Expanded row panel: MMR under each CR column + info strip
                if isExpanded then
                    local lineH = panelFontSize + 5

                    -- Class-colored divider line
                    local divLine = cardFrame:CreateTexture(nil, "OVERLAY")
                    divLine:SetTexture("Interface\\Buttons\\WHITE8x8")
                    divLine:SetVertexColor(classColorInfo.r, classColorInfo.g, classColorInfo.b, 0.45)
                    divLine:SetPoint("TOPLEFT", cardFrame, "TOPLEFT", 10, -rowHeight)
                    divLine:SetSize(rowWidth - 20, 1)
                    table.insert(f.rowBackgrounds, divLine)

                    -- Spec-aware MMR lookup (newest mmrHistory → lastKnownMMR → mmrData)
                    local function getBracketMMR(bKey)
                        local charDB = PVPHUB_DB[entry.char]
                        if not charDB then return nil end
                        local isSpecBracket = (bKey == "ratingShuffle" or bKey == "ratingBlitz")
                        local currentSpecID = isSpecBracket and (charDB.specID or charDB.lastActiveSpecID) or nil
                        if charDB.mmrHistory and charDB.mmrHistory[bKey] then
                            local hist = charDB.mmrHistory[bKey]
                            for i = #hist, 1, -1 do
                                local m = hist[i]
                                if m.postMatchMMR and m.postMatchMMR > 0 then
                                    if not isSpecBracket or not currentSpecID or m.specID == currentSpecID then
                                        return m.postMatchMMR
                                    end
                                end
                            end
                            if isSpecBracket then return nil end
                        end
                        if charDB.lastKnownMMR and charDB.lastKnownMMR[bKey] then
                            if isSpecBracket and currentSpecID then
                                local d = charDB.lastKnownMMR[bKey][currentSpecID]
                                if type(d) == "table" and d.mmr and d.mmr > 0 then return d.mmr end
                                return nil
                            else
                                local best = 0
                                for _, d in pairs(charDB.lastKnownMMR[bKey]) do
                                    if d.mmr and d.mmr > best then best = d.mmr end
                                end
                                if best > 0 then return best end
                            end
                        end
                        if charDB.mmrData and charDB.mmrData[bKey] then
                            local bData = charDB.mmrData[bKey]
                            if type(bData) == "table" then
                                if bData.mmr and bData.mmr > 0 then return bData.mmr end
                                if isSpecBracket and currentSpecID then
                                    local sd = bData[currentSpecID]
                                    if type(sd) == "table" and sd.mmr and sd.mmr > 0 then return sd.mmr end
                                    return nil
                                else
                                    local best = 0
                                    for _, sd in pairs(bData) do
                                        if type(sd) == "table" and sd.mmr and sd.mmr > best then best = sd.mmr end
                                    end
                                    if best > 0 then return best end
                                end
                            end
                        end
                        return nil
                    end

                    local function fmtMMR(val)
                        if not val or val == 0 then return "|cff666666—|r" end
                        return GetRatingColor(val) .. val .. "|r"
                    end

                    -- Place each MMR value at exactly the same x as its rating column above.
                    -- Format: "<value> MMR" so the number leads.
                    local mmrY = y - rowHeight - 5
                    local RATING_KEYS = { rating2v2=true, rating3v3=true, ratingShuffle=true, ratingBlitz=true, ratingRBG=true }
                    for colIdx, item in ipairs(values) do
                        if RATING_KEYS[item.key] then
                            -- Create on cardFrame (child of contentFrame) so it is collected
                            -- by GetChildren() and properly detached on the next UpdateContent.
                            local mmrTxt = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontWhite")
                            SafeSetFont(mmrTxt, panelFont, panelFontSize, "OUTLINE")
                            mmrTxt:SetShadowColor(0, 0, 0, 0.8)
                            mmrTxt:SetShadowOffset(1, -1)
                            mmrTxt:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", f.xOffsets[colIdx] - 20, mmrY)
                            mmrTxt:SetText(fmtMMR(getBracketMMR(item.key)) .. " |cff888888MMR|r")
                            table.insert(f.rowBackgrounds, mmrTxt)
                        end
                    end

                    -- Last updated + realm: sits at the same y as the MMR strip,
                    -- anchored under the character name column (left edge).
                    local lastSeenStr = "|cff666666Unknown|r"
                    if data.lastSeen then
                        local diff = math.floor((GetServerTime() - data.lastSeen) / 86400)
                        if diff == 0 then
                            lastSeenStr = "|cff44ff44Today|r"
                        elseif diff == 1 then
                            lastSeenStr = "|cffccff44Yesterday|r"
                        elseif diff < 7 then
                            lastSeenStr = string.format("|cffffaa22%d days ago|r", diff)
                        else
                            lastSeenStr = string.format("|cffff6644%d days ago|r", diff)
                        end
                    end
                    local realm = entry.char:match("%-(.+)$") or "Unknown"
                    local charNameX = f.xOffsets[1] - 20 + (hasClassIcon and (rowHeight + 16) or 0)

                    -- Line 1: Last updated
                    -- Created on cardFrame so it is cleaned up by GetChildren() next cycle.
                    local infoRow = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontWhite")
                    SafeSetFont(infoRow, panelFont, panelFontSize, "OUTLINE")
                    infoRow:SetShadowColor(0, 0, 0, 0.8)
                    infoRow:SetShadowOffset(1, -1)
                    infoRow:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", charNameX, mmrY)
                    infoRow:SetText(string.format("|cffaaaaaaLast updated:|r %s", lastSeenStr))
                    table.insert(f.rowBackgrounds, infoRow)

                    -- Line 2: Realm (directly below)
                    local realmRow = cardFrame:CreateFontString(nil, "OVERLAY", "GameFontWhite")
                    SafeSetFont(realmRow, panelFont, panelFontSize, "OUTLINE")
                    realmRow:SetShadowColor(0, 0, 0, 0.8)
                    realmRow:SetShadowOffset(1, -1)
                    realmRow:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", charNameX, mmrY - lineH)
                    realmRow:SetText(string.format("|cffaaaaaaRealm:|r |cffffcc00%s|r", realm))
                    table.insert(f.rowBackgrounds, realmRow)
                end

                -- Create invisible background button to handle gaps between columns
                local backgroundBtn = CreateFrame("Button", nil, f.contentFrame)
                backgroundBtn:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", 0, y)
                backgroundBtn:SetSize(rowWidth, cardTotalH)
                backgroundBtn:SetFrameLevel(f.contentFrame:GetFrameLevel() + 1) -- Lower priority than column buttons
                backgroundBtn:SetScript("OnEnter", function()
                    hoverBG:Show()
                    local hbr = math.min(1.0, cardBorderR * 1.6)
                    local hbg = math.min(1.0, cardBorderG * 1.6)
                    local hbb = math.min(1.0, cardBorderB * 1.6)
                    local hba = math.min(1.0, cardBorderA * 1.4)
                    topLine:SetGradient("HORIZONTAL", CreateColor(hbr,hbg,hbb,hba), CreateColor(hbr,hbg,hbb,0))
                    botLine:SetGradient("HORIZONTAL", CreateColor(hbr,hbg,hbb,hba), CreateColor(hbr,hbg,hbb,0))
                    accentStrip:SetColorTexture(math.min(1,classColorInfo.r*1.5), math.min(1,classColorInfo.g*1.5), math.min(1,classColorInfo.b*1.5), 1.0)
                    accentStrip:SetWidth(11)
                end)
                backgroundBtn:SetScript("OnLeave", function()
                    hoverBG:Hide()
                    topLine:SetGradient("HORIZONTAL", CreateColor(cardBorderR,cardBorderG,cardBorderB,cardBorderA), CreateColor(cardBorderR,cardBorderG,cardBorderB,0))
                    botLine:SetGradient("HORIZONTAL", CreateColor(cardBorderR,cardBorderG,cardBorderB,cardBorderA), CreateColor(cardBorderR,cardBorderG,cardBorderB,0))
                    accentStrip:SetColorTexture(classColorInfo.r, classColorInfo.g, classColorInfo.b, 1.0)
                    accentStrip:SetWidth(8)
                end)
                backgroundBtn:RegisterForClicks("LeftButtonUp")
                backgroundBtn:SetScript("OnClick", nil)

                -- Create column content
                for i, item in ipairs(values) do
                    local val = item.value
                    local key = item.key

                    -- Resolve column width for this slot — must match the scaled widths used
                    -- when building xOffsets, otherwise buttons and text drift at non-default font sizes.
                    local colWidth = math.ceil(((visibleHeaders[i] and visibleHeaders[i].minWidth) or UI_CONSTANTS.COLUMN_WIDTHS.standard or 85) * fontScale)

                    local txt = cardFrame:CreateFontString(nil, "OVERLAY")
                    local fontSize = 12
                    SafeSetFont(txt, currentFont, fontSize, "OUTLINE")
                    table.insert(f.fontStrings, txt)
                    txt:SetShadowColor(0, 0, 0, 0.7)
                    txt:SetShadowOffset(1, -1)

                    local rowBackgroundHeight = dynamicRowHeight - 2
                    local verticalOffset = math.floor((rowBackgroundHeight - fontSize) / 2) + 1

                    local charColOffset = (key == "character" and hasClassIcon) and (rowHeight + 16) or 0
                    txt:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", f.xOffsets[i] - 20 + charColOffset, y - verticalOffset)
                    local usableWidth = colWidth - charColOffset - 6
                    txt:SetWidth(usableWidth)
                    txt:SetNonSpaceWrap(false)
                    txt:SetWordWrap(false)
                    txt:SetJustifyH("LEFT")
                    txt:SetText(val)

                    -- Blink a rating that just changed (see NoteRatingChange)
                    if key == "rating2v2" or key == "rating3v3" or key == "ratingRBG"
                       or key == "ratingShuffle" or key == "ratingBlitz" then
                        local _, shownSpecID = GetShuffleDisplayInfo(data, entry.char, key)
                        local _, changeAge = PVPHUB.GetRecentRatingChange(entry.char, key, shownSpecID)
                        if PVPHUB.IsRatingChangeFresh(changeAge) then
                            PVPHUB.FlashRegion(txt)
                        end
                    end

                    -- Create tooltip areas (invisible) for specific columns that need tooltips
                    local tooltipBtn = CreateFrame("Button", nil, f.contentFrame)
                    tooltipBtn:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", f.xOffsets[i] - 20, y)
                    
                    tooltipBtn:SetSize(colWidth, dynamicRowHeight - 2)
                    if key == "character" then
                        tooltipBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
                    end
                    
                    tooltipBtn:SetFrameLevel(f.contentFrame:GetFrameLevel() + 10)
                    tooltipBtn.charName = entry.char
                    
                    -- Add note icon for character column (only when note exists)
                    if key == "character" then
                        local hasNote = PVPHUB_DB[entry.char] and PVPHUB_DB[entry.char].note and PVPHUB_DB[entry.char].note ~= ""
                        if hasNote then
                            local noteIconBtn = CreateFrame("Button", nil, f.contentFrame)
                            noteIconBtn:SetSize(16, 16)
                            -- Anchor to a fixed position near the right edge of the character column
                            -- so it never bleeds into the next (honor) column.
                            -- Column right edge in contentFrame coords = xOffsets[i] - 20 + colWidth
                            -- Place icon with its right edge 4px before the column boundary.
                            local noteX = f.xOffsets[i] - 20 + colWidth - 20
                            local noteY = y - math.floor((rowHeight - 16) / 2)
                            noteIconBtn:SetPoint("TOPLEFT", f.contentFrame, "TOPLEFT", noteX, noteY)
                            noteIconBtn:SetFrameLevel(f.contentFrame:GetFrameLevel() + 20) -- Higher than tooltipBtn
                            
                            local noteIconTexture = noteIconBtn:CreateTexture(nil, "ARTWORK")
                            noteIconTexture:SetAllPoints()
                            noteIconTexture:SetTexture("Interface\\Icons\\INV_Inscription_Parchment")
                            noteIconTexture:SetVertexColor(1, 0.82, 0, 1) -- Gold
                            
                            -- Show note on hover
                            noteIconBtn:SetScript("OnEnter", function(self)
                                GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                                GameTooltip:SetText("|cffFFD700Note:|r", 1, 1, 1, 1, true)
                                GameTooltip:AddLine(PVPHUB_DB[entry.char].note, 0.9, 0.9, 0.7, true)
                                GameTooltip:Show()
                            end)
                            noteIconBtn:SetScript("OnLeave", function()
                                GameTooltip:Hide()
                            end)
                            
                            table.insert(f.rowBackgrounds, noteIconBtn)
                        end
                    end
                    
                    -- Combined scripts - handle both highlighting and tooltips
                    tooltipBtn:SetScript("OnEnter", function()
                        hoverBG:Show()
                        local hbr = math.min(1.0, cardBorderR * 1.6)
                        local hbg = math.min(1.0, cardBorderG * 1.6)
                        local hbb = math.min(1.0, cardBorderB * 1.6)
                        local hba = math.min(1.0, cardBorderA * 1.4)
                        topLine:SetGradient("HORIZONTAL", CreateColor(hbr,hbg,hbb,hba), CreateColor(hbr,hbg,hbb,0))
                        botLine:SetGradient("HORIZONTAL", CreateColor(hbr,hbg,hbb,hba), CreateColor(hbr,hbg,hbb,0))
                        accentStrip:SetColorTexture(math.min(1,classColorInfo.r*1.5), math.min(1,classColorInfo.g*1.5), math.min(1,classColorInfo.b*1.5), 1.0)
                        accentStrip:SetWidth(11)

                        -- Show character tooltip for character column
                        if key == "character" then
                            ShowCharacterTooltip(entry.char, tooltipBtn)
                        -- Show tooltip for shuffle ratings
                        elseif key == "ratingShuffle" then
                            local shuffleData = data.ratingShuffle
                            
                            if type(shuffleData) == "table" then
                                local specCount = 0
                                local specsWithRating = {}
                                
                                -- Count specs with ratings > 0
                                for specID, rating in pairs(shuffleData) do
                                    if rating > 0 then
                                        specCount = specCount + 1
                                        table.insert(specsWithRating, {specID = specID, rating = rating})
                                    end
                                end
                                
                                -- Show tooltip if there are any specs with ratings > 0
                                if specCount > 0 then
                                    ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "ratingShuffle", shuffleData)
                                end
                            elseif type(shuffleData) == "number" and shuffleData > 0 then
                                ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "ratingShuffle", shuffleData)
                            end
                        -- Show tooltip for blitz ratings
                        elseif key == "ratingBlitz" then
                            local blitzData = data.ratingBlitz
                            if type(blitzData) == "table" then
                                local specCount = 0
                                local specsWithRating = {}
                                
                                -- Count specs with ratings > 0
                                for specID, rating in pairs(blitzData) do
                                    if rating > 0 then
                                        specCount = specCount + 1
                                        table.insert(specsWithRating, {specID = specID, rating = rating})
                                    end
                                end
                                
                                -- Show tooltip if there are any specs with ratings > 0
                                if specCount > 0 then
                                    ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "ratingBlitz", blitzData)
                                end
                            elseif type(blitzData) == "number" and blitzData > 0 then
                                ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "ratingBlitz", blitzData)
                            end
                        -- Show tooltip for RBG rating with MMR
                        elseif key == "ratingRBG" then
                            local rbgRating = data.ratingRBG
                            if rbgRating and rbgRating > 0 then
                                ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "ratingRBG", rbgRating)
                            end
                        -- Show tooltip for honor (current / cap)
                        elseif key == "honor" then
                            local honorAmount = data.honor or 0
                            GameTooltip:SetOwner(tooltipBtn, "ANCHOR_CURSOR")
                            GameTooltip:SetText("|cffe6cc80Honor|r", 1, 1, 1)
                            GameTooltip:AddLine("Earned from PvP activities.", 1, 0.82, 0)
                            GameTooltip:AddLine(" ", 1, 1, 1)
                            local honorColor = GetCurrencyColor(honorAmount, "honor", data)
                            local capInfo = C_CurrencyInfo.GetCurrencyInfo(CURRENCY_IDS.honor)
                            if capInfo and capInfo.maxQuantity and capInfo.maxQuantity > 0 then
                                GameTooltip:AddDoubleLine("Current:", honorColor .. FormatNumber(honorAmount) .. "|r / |cffffffff" .. FormatNumber(capInfo.maxQuantity) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            else
                                GameTooltip:AddDoubleLine("Current:", honorColor .. FormatNumber(honorAmount) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            end
                            if capInfo and capInfo.quantityEarnedThisWeek and capInfo.quantityEarnedThisWeek > 0 then
                                GameTooltip:AddDoubleLine("Earned this week:", "|cffffffff" .. FormatNumber(capInfo.quantityEarnedThisWeek) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            end
                            GameTooltip:Show()
                        -- Show tooltip for conquest
                        elseif key == "conquest" then
                            local currentAmount = data.conquest or 0
                            GameTooltip:SetOwner(tooltipBtn, "ANCHOR_CURSOR")
                            GameTooltip:SetText("|cff0070ddConquest|r", 1, 1, 1)
                            GameTooltip:AddLine("Earned from PvP activities.", 1, 0.82, 0)
                            GameTooltip:AddLine(" ", 1, 1, 1)
                            local capInfo      = C_CurrencyInfo.GetCurrencyInfo(CURRENCY_IDS.conquest)
                            local seasonCap    = capInfo and capInfo.maxQuantity and capInfo.maxQuantity > 0 and capInfo.maxQuantity or nil
                            local weeklyData   = data.conquestWeeklyData
                            local seasonEarned = weeklyData and weeklyData.seasonMaximum and weeklyData.seasonMaximum > 0 and weeklyData.seasonMaximum or nil
                            local cappedThisWeek = weeklyData and weeklyData.cappedThisWeek
                            local weeklyEarned = capInfo and capInfo.quantityEarnedThisWeek or 0
                            -- Season progress — the primary metric
                            if seasonEarned then
                                local seasonColor = cappedThisWeek and "|cffff4444" or "|cffffff00"
                                if seasonCap then
                                    GameTooltip:AddDoubleLine("Season:", seasonColor .. FormatNumber(seasonEarned) .. "|r / |cffffffff" .. FormatNumber(seasonCap) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                                else
                                    GameTooltip:AddDoubleLine("Season:", "|cffffffff" .. FormatNumber(seasonEarned) .. "|r  |cff888888(uncapped)|r", 0.7, 0.7, 0.7, 1, 1, 1)
                                end
                            end
                            -- Weekly cap status
                            if cappedThisWeek then
                                GameTooltip:AddDoubleLine("This week:", "|cff00ff00Capped|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            elseif weeklyEarned > 0 then
                                GameTooltip:AddDoubleLine("This week:", "|cffffff00" .. FormatNumber(weeklyEarned) .. "|r earned", 0.7, 0.7, 0.7, 1, 1, 1)
                            end
                            -- Wallet — what you currently have to spend on gear (no cap denominator: same number as season cap would just confuse)
                            local currentColor = GetCurrencyColor(currentAmount, "conquest", data)
                            GameTooltip:AddDoubleLine("Current:", currentColor .. FormatNumber(currentAmount) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            GameTooltip:Show()
                        -- Show tooltip for bloody tokens
                        elseif key == "bloodstones" then
                            local currentAmount = data.bloodstones or 0
                            GameTooltip:SetOwner(tooltipBtn, "ANCHOR_CURSOR")
                            GameTooltip:SetText("|cff9b59b6Heliotrope|r", 1, 1, 1)
                            GameTooltip:AddLine("Infused Heliotrope — used for PvP crafting.", 1, 0.82, 0)
                            GameTooltip:AddLine(" ", 1, 1, 1)
                            GameTooltip:AddDoubleLine("Current:", "|cffffffff" .. FormatNumber(currentAmount) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            GameTooltip:Show()
                        elseif key == "bloodytokens" then
                            local currentAmount = data.bloodytokens or 0
                            GameTooltip:SetOwner(tooltipBtn, "ANCHOR_CURSOR")
                            GameTooltip:SetText("|cffff2020Bloody Tokens|r", 1, 1, 1)
                            GameTooltip:AddLine("Earned from War Mode activities.", 1, 0.82, 0)
                            GameTooltip:AddLine(" ", 1, 1, 1)
                            local capInfo      = C_CurrencyInfo.GetCurrencyInfo(CURRENCY_IDS.bloodytokens)
                            local seasonCap    = capInfo and capInfo.maxQuantity and capInfo.maxQuantity > 0 and capInfo.maxQuantity or nil
                            local weeklyData   = data.bloodytokensWeeklyData
                            local seasonEarned = weeklyData and weeklyData.seasonMaximum and weeklyData.seasonMaximum > 0 and weeklyData.seasonMaximum or nil
                            local cappedThisWeek = weeklyData and weeklyData.cappedThisWeek
                            local weeklyEarned = capInfo and capInfo.quantityEarnedThisWeek or 0
                            -- Season progress
                            if seasonEarned then
                                local seasonColor = cappedThisWeek and "|cffff4444" or "|cffffff00"
                                if seasonCap then
                                    GameTooltip:AddDoubleLine("Season:", seasonColor .. FormatNumber(seasonEarned) .. "|r / |cffffffff" .. FormatNumber(seasonCap) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                                else
                                    GameTooltip:AddDoubleLine("Season:", "|cffffffff" .. FormatNumber(seasonEarned) .. "|r  |cff888888(uncapped)|r", 0.7, 0.7, 0.7, 1, 1, 1)
                                end
                            end
                            -- Weekly cap status
                            if cappedThisWeek then
                                GameTooltip:AddDoubleLine("This week:", "|cff00ff00Capped|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            elseif weeklyEarned > 0 then
                                GameTooltip:AddDoubleLine("This week:", "|cffffff00" .. FormatNumber(weeklyEarned) .. "|r earned", 0.7, 0.7, 0.7, 1, 1, 1)
                            end
                            -- Wallet
                            local currentColor = GetCurrencyColor(currentAmount, "bloodytokens", data)
                            GameTooltip:AddDoubleLine("Current:", currentColor .. FormatNumber(currentAmount) .. "|r", 0.7, 0.7, 0.7, 1, 1, 1)
                            GameTooltip:Show()
                        -- Show tooltip for 2v2 rating with MMR
                        elseif key == "rating2v2" then
                            local rating = data.rating2v2
                            if rating and rating > 0 then
                                ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "rating2v2", rating)
                            end
                        -- Show tooltip for 3v3 rating with MMR
                        elseif key == "rating3v3" then
                            local rating = data.rating3v3
                            if rating and rating > 0 then
                                ShowPVPHUBRatingTooltip(tooltipBtn, entry.char, "rating3v3", rating)
                            end
                        end
                    end)
                    tooltipBtn:SetScript("OnLeave", function()
                        hoverBG:Hide()
                        topLine:SetGradient("HORIZONTAL", CreateColor(cardBorderR,cardBorderG,cardBorderB,cardBorderA), CreateColor(cardBorderR,cardBorderG,cardBorderB,0))
                        botLine:SetGradient("HORIZONTAL", CreateColor(cardBorderR,cardBorderG,cardBorderB,cardBorderA), CreateColor(cardBorderR,cardBorderG,cardBorderB,0))
                        accentStrip:SetColorTexture(classColorInfo.r, classColorInfo.g, classColorInfo.b, 1.0)
                        accentStrip:SetWidth(8)
                        if key == "character" then
                            HideCharacterTooltip()
                        else
                            GameTooltip:Hide()
                            ClosePVPHUBRatingTooltip()
                        end
                    end)
                    
                    -- Character selection and pin functionality
                    if key == "character" then
                        tooltipBtn:SetScript("OnClick", function(self, button)
                            if button == "LeftButton" then
                                -- Toggle expand; clicking the expanded char collapses it
                                if PVPHUB.expandedChar == self.charName then
                                    PVPHUB.expandedChar = nil
                                    PVPHUB.selectedChar = nil
                                else
                                    PVPHUB.expandedChar = self.charName
                                    PVPHUB.selectedChar = self.charName
                                end
                                f:UpdateContent()
                            elseif button == "RightButton" then
                                f:ShowCharacterMenu(self, self.charName)
                            end
                        end)
                    else
                        -- Non-character columns: left-click toggles expand
                        tooltipBtn:SetScript("OnClick", function(self, button)
                            if button == "LeftButton" then
                                if PVPHUB.expandedChar == entry.char then
                                    PVPHUB.expandedChar = nil
                                    PVPHUB.selectedChar = nil
                                else
                                    PVPHUB.expandedChar = entry.char
                                    PVPHUB.selectedChar = entry.char
                                end
                                f:UpdateContent()
                            end
                        end)
                    end

                    table.insert(f.rows, txt)
                end -- End of for i, item in ipairs(values) do
                end -- End of if entry.isGroupHeader else
            end -- End of for _, entry in ipairs(displayList)

            -- Set content frame height
            f.contentFrame:SetHeight(math.max(contentHeight, 100))

            -- Create/update summary
            if not f.summaryTopLine then
                f.summaryTopLine = f:CreateTexture(nil, "ARTWORK")
                f.summaryTopLine:SetTexture("Interface\\Buttons\\WHITE8x8")
                f.summaryTopLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.SUMMARY_LINE))
                f.summaryTopLine:SetSize(math.min(dynamicContentWidth - 30, f:GetWidth() - 40), 1) -- Content width minus margin; never wider than the window (the card view is narrower than the columns)
                f.summaryTopLine:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 20, 50) -- Moved down from 72 to 50
            else
                f.summaryTopLine:SetVertexColor(unpack(UI_CONSTANTS.COLORS.SUMMARY_LINE))
                -- Update summary line width to match dynamic content width with proper margin
                f.summaryTopLine:SetSize(math.min(dynamicContentWidth - 30, f:GetWidth() - 40), 1) -- Content width minus margin; never wider than the window (the card view is narrower than the columns)
            end

            -- Always keep summary text white regardless of theme

            if not f.honorText then
                -- Three separate FontStrings so tooltip buttons track exact text bounds
                f.honorText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                f.honorText:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 25, 33)
                f.honorText:SetShadowColor(0, 0, 0, 0.7)
                f.honorText:SetShadowOffset(1, -1)

                f.conquestText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                f.conquestText:SetPoint("LEFT", f.honorText, "RIGHT", 6, 0)
                f.conquestText:SetShadowColor(0, 0, 0, 0.7)
                f.conquestText:SetShadowOffset(1, -1)

                f.goldText = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
                f.goldText:SetPoint("LEFT", f.conquestText, "RIGHT", 6, 0)
                f.goldText:SetShadowColor(0, 0, 0, 0.7)
                f.goldText:SetShadowOffset(1, -1)

                -- Keep summaryText as alias so existing references still work
                f.summaryText = f.honorText

                -- Local formatNumber function for tooltips
                local function tooltipFormatNumber(num)
                    local formatted = tostring(num)
                    local k
                    while true do
                        formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", '%1.%2')
                        if k == 0 then break end
                    end
                    return formatted
                end

                -- Tooltip buttons anchored directly to their FontString so they always align
                -- Honor tooltip button
                f.honorTooltipBtn = CreateFrame("Button", nil, f)
                f.honorTooltipBtn:SetPoint("TOPLEFT", f.honorText, "TOPLEFT", 0, 0)
                f.honorTooltipBtn:SetPoint("BOTTOMRIGHT", f.honorText, "BOTTOMRIGHT", 0, 0)
                f.honorTooltipBtn:SetFrameLevel(f:GetFrameLevel() + 1)
                
                f.honorTooltipBtn:SetScript("OnEnter", function()
                    -- Collect character data
                    local honorThreshold = (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.honorThreshold) or 0
                    local charData = {}
                    for charKey, data in pairs(PVPHUB_DB) do
                        if type(data) == "table" and charKey ~= "settings" and not IsCharacterHidden(charKey) and (data.honor or 0) > honorThreshold then
                            table.insert(charData, {
                                char = charKey,
                                honor = data.honor or 0,
                                class = data.class or "WARRIOR"
                            })
                        end
                    end

                    -- Sort by highest honor
                    table.sort(charData, function(a, b) return a.honor > b.honor end)

                    local entries = {}
                    for _, entry in ipairs(charData) do
                        local classColor = RAID_CLASS_COLORS[entry.class] or RAID_CLASS_COLORS["WARRIOR"]
                        local coloredName = string.format("|cff%02x%02x%02x%s|r",
                            classColor.r * 255, classColor.g * 255, classColor.b * 255, entry.char)
                        table.insert(entries, { char = entry.char, coloredName = coloredName,
                            value = "|cffffffff" .. tooltipFormatNumber(entry.honor) .. "|r" })
                    end

                    ShowTotalsPopup(f.honorTooltipBtn, "Total Honor", { 1, 0.42, 0 }, entries)
                end)

                
                -- Conquest tooltip button
                f.conquestTooltipBtn = CreateFrame("Button", nil, f)
                f.conquestTooltipBtn:SetPoint("TOPLEFT", f.conquestText, "TOPLEFT", 0, 0)
                f.conquestTooltipBtn:SetPoint("BOTTOMRIGHT", f.conquestText, "BOTTOMRIGHT", 0, 0)
                f.conquestTooltipBtn:SetFrameLevel(f:GetFrameLevel() + 1)
                
                f.conquestTooltipBtn:SetScript("OnEnter", function()
                    -- Collect character data. Excludes characters that haven't
                    -- logged in since the season changed (see
                    -- IsCharacterStaleThisSeason) — Blizzard zeroes Conquest
                    -- out at the season boundary, so a stale character's
                    -- cached data.conquest is a known-wrong pre-reset amount,
                    -- same reasoning as the totalConquest summary above.
                    local conquestThreshold = (PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.conquestThreshold) or 0
                    local charData = {}
                    for charKey, data in pairs(PVPHUB_DB) do
                        if type(data) == "table" and charKey ~= "settings" and not IsCharacterHidden(charKey)
                           and not IsCharacterStaleThisSeason(charKey) and (data.conquest or 0) > conquestThreshold then
                            table.insert(charData, {
                                char = charKey,
                                conquest = data.conquest or 0,
                                class = data.class or "WARRIOR"
                            })
                        end
                    end

                    -- Sort by highest conquest
                    table.sort(charData, function(a, b) return a.conquest > b.conquest end)

                    local entries = {}
                    for _, entry in ipairs(charData) do
                        local classColor = RAID_CLASS_COLORS[entry.class] or RAID_CLASS_COLORS["WARRIOR"]
                        local coloredName = string.format("|cff%02x%02x%02x%s|r",
                            classColor.r * 255, classColor.g * 255, classColor.b * 255, entry.char)
                        table.insert(entries, { char = entry.char, coloredName = coloredName,
                            value = "|cffffffff" .. tooltipFormatNumber(entry.conquest) .. "|r" })
                    end

                    ShowTotalsPopup(f.conquestTooltipBtn, "Total Conquest", { 0.64, 0.21, 0.93 }, entries)
                end)

                
                -- Gold tooltip button
                f.goldTooltipBtn = CreateFrame("Button", nil, f)
                f.goldTooltipBtn:SetPoint("TOPLEFT", f.goldText, "TOPLEFT", 0, 0)
                f.goldTooltipBtn:SetPoint("BOTTOMRIGHT", f.goldText, "BOTTOMRIGHT", 0, 0)
                f.goldTooltipBtn:SetFrameLevel(f:GetFrameLevel() + 1)
                
                f.goldTooltipBtn:SetScript("OnEnter", function()
                    -- Collect character data
                    local goldThreshold = ((PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.goldThreshold) or 0) * 10000 -- gold -> copper
                    local charData = {}
                    for charKey, data in pairs(PVPHUB_DB) do
                        if type(data) == "table" and charKey ~= "settings" and not IsCharacterHidden(charKey) and (data.gold or 0) > goldThreshold then
                            table.insert(charData, {
                                char = charKey,
                                gold = data.gold or 0,
                                class = data.class or "WARRIOR"
                            })
                        end
                    end

                    -- Sort by highest gold
                    table.sort(charData, function(a, b) return a.gold > b.gold end)

                    local function FormatGoldCopper(copper)
                        local goldAmount = copper / 10000 -- Convert copper to gold
                        if goldAmount >= 1000000 then
                            return string.format("%.1fM", goldAmount / 1000000)
                        elseif goldAmount >= 1000 then
                            return string.format("%.1fk", goldAmount / 1000)
                        else
                            return string.format("%.0f", goldAmount)
                        end
                    end

                    local entries = {}

                    -- Warband Bank first — account-wide, not a character, so
                    -- it has no delete button (nil char) and isn't part of
                    -- the per-character loop above. Only shown once we've
                    -- actually fetched a value (see FetchWarbandGold).
                    if PVPHUB_SETTINGS.warbandGold then
                        table.insert(entries, {
                            char = nil,
                            coloredName = "|cff00ccffWarband Bank|r",
                            value = "|cffffffff" .. FormatGoldCopper(PVPHUB_SETTINGS.warbandGold) .. "|r",
                        })
                    end

                    for _, entry in ipairs(charData) do
                        local classColor = RAID_CLASS_COLORS[entry.class] or RAID_CLASS_COLORS["WARRIOR"]
                        local coloredName = string.format("|cff%02x%02x%02x%s|r",
                            classColor.r * 255, classColor.g * 255, classColor.b * 255, entry.char)
                        table.insert(entries, { char = entry.char, coloredName = coloredName,
                            value = "|cffffffff" .. FormatGoldCopper(entry.gold) .. "|r" })
                    end

                    ShowTotalsPopup(f.goldTooltipBtn, "Total Gold", { 1, 1, 0 }, entries)
                end)

            end
            
            -- Match the user's font and size settings
            SafeSetFont(f.honorText,    currentFont, 12, "OUTLINE")
            SafeSetFont(f.conquestText, currentFont, 12, "OUTLINE")
            SafeSetFont(f.goldText,     currentFont, 12, "OUTLINE")
            table.insert(f.fontStrings, f.honorText)
            table.insert(f.fontStrings, f.conquestText)
            table.insert(f.fontStrings, f.goldText)

            -- Always keep summary text white
            f.honorText:SetTextColor(1, 1, 1, 1)
            f.conquestText:SetTextColor(1, 1, 1, 1)
            f.goldText:SetTextColor(1, 1, 1, 1)

            -- Format numbers with thousand separators (decimal points)
            local function formatNumber(num)
                local formatted = tostring(num)
                local k
                while true do
                    formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", '%1.%2')
                    if k == 0 then break end
                end
                return formatted
            end

            -- Format total gold nicely
            local totalGoldFormatted = ""
            local goldAmount = totalGold / 10000 -- Convert copper to gold
            if goldAmount >= 1000000 then
                totalGoldFormatted = string.format("%.1fM", goldAmount / 1000000)
            elseif goldAmount >= 1000 then
                totalGoldFormatted = string.format("%.1fk", goldAmount / 1000)
            else
                totalGoldFormatted = string.format("%.0f", goldAmount)
            end

            -- Format summary text with currency icons matching column headers
            local honorIcon = "|T1455894:0:0:0:0|t"  -- Same as column header
            local conquestIcon = "|T1523630:0:0:0:0|t"  -- Same as column header
            local goldIcon = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:0:0|t"
            
            -- Each FontString is auto-sized to its content; buttons track them via anchors
            f.honorText:SetText(string.format("%s Honor: %s", honorIcon, formatNumber(totalHonor)))
            -- "0" and "we can't know yet" are different states. Right after a
            -- season change every character still holds last season's Conquest,
            -- all of it gets suppressed, and a flat 0 then looks like the addon
            -- lost the data rather than like it's waiting for each character to
            -- log in and report a real balance.
            local conquestDisplay = formatNumber(totalConquest)
            if totalConquest == 0 and conquestHiddenByStale then
                conquestDisplay = "|cff777777—|r"
            end
            f.conquestText:SetText(string.format("%s Conquest: %s", conquestIcon, conquestDisplay))
            f.goldText:SetText(string.format("%s Gold: %s", goldIcon, totalGoldFormatted))

            -- Update Note section - single line only
            if not f.updateNote then
                -- Single line: Icon + Note + Season info
                f.updateNote = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
                f.updateNote:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 25, 8) -- Moved closer to bottom border
                f.updateNote:SetShadowColor(0, 0, 0, 0.8)
                f.updateNote:SetShadowOffset(1, -1)
                f.updateNote:SetWidth(UI_CONSTANTS.CONTENT_WIDTH - 40)
                f.updateNote:SetJustifyH("LEFT")
            end
            
            -- Apply default font only (never changes with user selection)
            RegisterTrackedFont(f.updateNote, 11, "OUTLINE")
            
            -- Update colors for note line
            f.updateNote:SetTextColor(0.9, 0.85, 0.5, 1) -- Keep warm yellow for visibility
            f.updateNote:SetShadowColor(0, 0, 0, 0.8)
            f.updateNote:SetShadowOffset(1, -1)
            
            -- Set the content for the single note line
            f.updateNote:SetText("|TInterface\\Icons\\achievement_pvp_a_01:16|t Many new features with PVP HUB 7.0 - take your time and look around!")
            
            -- Dynamic height adjustment based on content
            if not PVPHUB_SETTINGS.windowSize or not PVPHUB_SETTINGS.windowSize.userResized then
                local characterCount = #sorted
                local headerHeight = 120  -- Header area with buttons
                local footerHeight = 60   -- Footer area
                local dynamicRowHeight = GetDynamicRowHeight()
                local characterRowsHeight = characterCount * dynamicRowHeight
                local calculatedHeight = headerHeight + characterRowsHeight + footerHeight
                
                -- Comfortable minimum, grow with content
                local settingsBaselineHeight = 420
                local screenHeight = UIParent:GetHeight()
                local minHeight = settingsBaselineHeight
                local maxHeight = math.min(600, screenHeight * 0.60) -- Activate scrolling sooner
                local optimalHeight = math.min(maxHeight, math.max(minHeight, calculatedHeight))
                -- The card view has its own fixed height (modules/cards.lua)
                local cardView = PVPHUB.Cards and PVPHUB.Cards.IsActive() or false
                if cardView then
                    optimalHeight = PVPHUB.Cards.WindowHeight(f)
                end

                -- Only resize if significantly different from current height,
                -- except right after switching views: each view gets exactly
                -- its own size
                local currentHeight = f:GetHeight()
                local switched = (f._sizedForCards ~= cardView)
                f._sizedForCards = cardView
                if math.abs(currentHeight - optimalHeight) > ((switched or cardView) and 0.5 or 50) then
                    if PVPHUB.Cards then PVPHUB.Cards.KeepTopLeft(f) end
                    f:SetHeight(optimalHeight)
                    -- Save the list's size (not the card view's) but don't mark as user-resized
                    if not cardView then
                        PVPHUB_SETTINGS.windowSize = PVPHUB_SETTINGS.windowSize or {}
                        PVPHUB_SETTINGS.windowSize.height = optimalHeight
                    end
                end
            end
        end

        -- Remember which data this render was built from so PVPHUB_RefreshUI
        -- can skip identical rebuilds. Cleared first and only set once the
        -- render finished, so a render that errors is retried next time.
        local buildContent = f.UpdateContent
        function f:UpdateContent(...)
            local sig = PVPHUB._ComputeDisplaySignature()
            PVPHUB._mainRenderSig = nil
            buildContent(self, ...)
            PVPHUB._mainRenderSig = sig
        end

        PVPHUB.window = f
        if PVPHUB.Themes then PVPHUB.Themes:UpdateWindow(f) end
        tinsert(UISpecialFrames, f:GetName())

        -- Ensure window fits properly on screen after creation
        AdjustWindowToScreen(f)
        
        -- Only update content if we're in characters tab (we always start in characters tab now)
        if f.currentTab == "characters" then
            f:UpdateContent()
        end
    else
        PVPHUB.window:Show()
        if PVPHUB.Themes then PVPHUB.Themes:UpdateWindow(PVPHUB.window) end
        -- Trigger fade animation when reopening the window
        if PVPHUB.window.StartFadeInAnimation then
            PVPHUB.window.StartFadeInAnimation()
        end
    end
end




-- ============================================================
-- Shared module API — these locals are exposed on the PVPHUB
-- namespace so compact.lua and popups.lua (loaded after this
-- file) can reference them without breaking local scoping.
-- ============================================================
PVPHUB._UI_CONSTANTS                = UI_CONSTANTS
PVPHUB._PVPHUB_CONSTANTS            = PVPHUB_CONSTANTS
PVPHUB._IsInActivePvP               = IsInActivePvP
PVPHUB._GetCurrentTheme             = GetCurrentTheme
PVPHUB._IsCharacterHidden           = IsCharacterHidden
PVPHUB._GetRatingColor              = GetRatingColor
PVPHUB._GetShuffleDisplayInfo       = GetShuffleDisplayInfo
PVPHUB._IsSeasonDataCurrent         = IsSeasonDataCurrent
PVPHUB._ApplyModernScrollbarStyling = ApplyModernScrollbarStyling
PVPHUB._ApplyModernDropdownStyling  = ApplyModernDropdownStyling
PVPHUB._FormatNumber                = FormatNumber
PVPHUB._PVP_BRACKETS                = PVP_BRACKETS
PVPHUB._GetFullName                 = GetFullName
PVPHUB._PVPHubPrint                 = PVPHubPrint
PVPHUB._CreateCharacterName         = CreateCharacterName
PVPHUB._ShowCharacterTooltip        = ShowCharacterTooltip
PVPHUB._HideCharacterTooltip        = HideCharacterTooltip
PVPHUB._ShowPVPHUBRatingTooltip     = ShowPVPHUBRatingTooltip
PVPHUB._ClosePVPHUBRatingTooltip    = ClosePVPHUBRatingTooltip
PVPHUB._GetCachedSpecInfo           = GetCachedSpecInfo
PVPHUB._GetSeasonDisplayName        = GetSeasonDisplayName
-- Manage Characters (modules/characters.lua)
PVPHUB._HideCharacter               = HideCharacter
PVPHUB._UnhideCharacter             = UnhideCharacter
PVPHUB._RebuildHiddenSet            = RebuildHiddenSet
PVPHUB._SnapshotWipeBackup          = SnapshotWipeBackup


-- Honor Warning System (Current Character Only)
local ShowHonorWarning  -- forward declaration; defined below
local function CheckHonorWarnings()
    -- Check if honor warnings are disabled
    if PVPHUB_SETTINGS.disableHonorWarnings then
        return -- Exit early if warnings are disabled
    end
    
    local currentChar = GetFullName()
    if not currentChar or not PVPHUB_DB[currentChar] then return end
    
    local currentHonor = PVPHUB_DB[currentChar].honor or 0
    -- Warn once honor is within 1000 of the actual cap so this doesn't go
    -- stale if Blizzard changes the honor cap; 14000 is just the fallback.
    local warningThreshold = 14000
    local honorInfo = C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo and C_CurrencyInfo.GetCurrencyInfo(1792)
    if honorInfo and honorInfo.maxQuantity and honorInfo.maxQuantity > 0 then
        warningThreshold = honorInfo.maxQuantity - 1000
    end
    
    -- Initialize honor warnings table if it doesn't exist
    PVPHUB_SETTINGS.honorWarnings = PVPHUB_SETTINGS.honorWarnings or {}
    
    -- Check if character hit 14k honor and hasn't been warned yet
    if currentHonor >= warningThreshold then
        if not PVPHUB_SETTINGS.honorWarnings[currentChar] then
            -- Mark as warned
            PVPHUB_SETTINGS.honorWarnings[currentChar] = true
            
            -- Show honor warning notification
            ShowHonorWarning(currentChar, currentHonor)
        end
    else
        -- Reset warning if honor dropped below threshold (allows re-warning)
        if PVPHUB_SETTINGS.honorWarnings[currentChar] then
            PVPHUB_SETTINGS.honorWarnings[currentChar] = nil
        end
    end
end

ShowHonorWarning = function(charName, honorAmount)
    -- Clean up character name - extract just the name part without server and fix any truncation issues
    local cleanName = charName
    if string.find(charName, "-") then
        cleanName = string.match(charName, "([^-]+)")  -- Get everything before the first dash
    end
    
    -- Remove "ba" prefix if present (database corruption fix)
    if cleanName and string.sub(cleanName, 1, 2) == "ba" then
        cleanName = string.sub(cleanName, 3)
    end
    
    -- Get class color for character name
    local classColor = "ff999999" -- Default grey to avoid conflicts with actual class colors
    if PVPHUB_DB[charName] and PVPHUB_DB[charName].class then
        local classColorData = RAID_CLASS_COLORS[PVPHUB_DB[charName].class]
        if classColorData and classColorData.colorStr then
            classColor = classColorData.colorStr
        end
    end
    
    -- Create a popup warning dialog with classic WoW styling.
    -- Fixed name (not GetTime()-suffixed): honor can drop below the warning
    -- threshold and re-trigger this multiple times per session, and a
    -- unique key per call would grow PVPHUB.Dialogs without bound for the
    -- rest of the session.
    local dialogName = "PVPHUB_HONOR_WARNING"
    PVPHUB.Dialogs[dialogName] = {
        text = string.format("|T1455894:16|t HONOR CAP WARNING\n\n|c%s%s|r has reached |cffFFD700%s Honor|r!",
            classColor, cleanName, FormatNumber(honorAmount)),
        button1 = "I got it bro",
        button2 = "Open PVP Hub",
        OnAccept = function()
            -- Dismiss - do nothing
        end,
        OnCancel = function()
            -- Open PVPHUB window to see all characters
            SlashCmdList["PVPHUB"]("")
        end,
        timeout = 0,
        whileDead = true,
        hideOnEscape = true,
        preferredIndex = 3,
    }
    PVPHUB.ShowDialog(dialogName)
    
    -- Also show a brief chat message (cleaned up)
    PVPHubPrint(string.format("|T1455894:14|t |cffff0000[PVPHUB]|r WARNING: %s has |cffFFD700%s Honor|r - Close to cap!",
        cleanName, FormatNumber(honorAmount)))
    
    -- Play a notification sound
    PlaySound(8959) -- "igQuestLogAbandonQuest" - attention-grabbing sound
end

-- Hook into the data update system
local function HookHonorTracking()
    -- Hook the UpdateAllData function to check for honor warnings
    if UpdateAllData then
        local originalUpdateAllData = UpdateAllData
        UpdateAllData = function()
            originalUpdateAllData()
            -- Check honor warnings after data is updated (current character only)
            C_Timer.After(0.1, CheckHonorWarnings)
        end
    end
end

-- Standalone function to update honor data without opening PVPHUB window
local function UpdateHonorDataStandalone()
    local currentChar = GetFullName()
    if not currentChar then return end
    
    -- Initialize character data if not exists
    PVPHUB_DB = PVPHUB_DB or {}
    PVPHUB_DB[currentChar] = PVPHUB_DB[currentChar] or {}
    
    -- Get honor currency (ID 1792 for honor points)
    local honorInfo = C_CurrencyInfo.GetCurrencyInfo(1792)
    if honorInfo then
        PVPHUB_DB[currentChar].honor = honorInfo.quantity or 0
    end
    
    -- Also update class info for color coding
    local _, class = UnitClass("player")
    if class then
        PVPHUB_DB[currentChar].class = class
    end
end

-- Initialize honor tracking with comprehensive event handling
local _pendingCurrencyRefresh = false
local honorTrackingFrame = CreateFrame("Frame")
honorTrackingFrame:RegisterEvent("ADDON_LOADED")
honorTrackingFrame:RegisterEvent("CURRENCY_DISPLAY_UPDATE")
honorTrackingFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
honorTrackingFrame:RegisterEvent("PLAYER_LOGIN")
-- Only register events that are valid in The War Within and relevant for honor/currency changes
honorTrackingFrame:RegisterEvent("QUEST_TURNED_IN")
honorTrackingFrame:RegisterEvent("CHAT_MSG_COMBAT_HONOR_GAIN")
honorTrackingFrame:RegisterEvent("CURRENCY_TRANSFER_SUCCESS")
honorTrackingFrame:SetScript("OnEvent", function(self, event, addonName, ...)
    -- Protect against addon conflicts and taint issues (mirrors PVPHUB.frame's
    -- main handler) so one bad event doesn't spam Lua errors.
    local success, errorMsg = pcall(function()
    if event == "ADDON_LOADED" and addonName == "PVPHUB" then
        -- Hook honor tracking after addon is loaded
        C_Timer.After(1, HookHonorTracking)
        -- Initial check (current character only)
        C_Timer.After(2, function()
            CheckHonorWarnings()
        end)
    elseif event == "CURRENCY_DISPLAY_UPDATE" or event == "CHAT_MSG_COMBAT_HONOR_GAIN" then
        -- Coalesce rapid-fire currency ticks (e.g. honor gained repeatedly
        -- during a match) into a single deferred refresh instead of
        -- stacking one full-window-rebuild PVPHUB_RefreshUI() call per tick.
        -- An honor kill fires both events, so they share the one timer
        -- (the chat event used to schedule its own update per kill).
        if not _pendingCurrencyRefresh then
            _pendingCurrencyRefresh = true
            C_Timer.After(0.5, function()
                _pendingCurrencyRefresh = false
                UpdateHonorDataStandalone()
                CheckHonorWarnings()
                PVPHUB_RefreshUI()
            end)
        end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_LOGIN" then
        -- Snapshot honor on login/zone change so DB is populated without opening PVPHUB.
        -- Skip the UI rebuild when entering a PvP instance: ratings haven't changed yet,
        -- and rebuilding the compact/main window causes the visible row-flash the user sees.
        local enteringPvP = IsInActivePvP()
        C_Timer.After(3, function()
            UpdateHonorDataStandalone()
            if not enteringPvP then
                CheckHonorWarnings()
                PVPHUB_RefreshUI()
            end
        end)

        -- Request PvP ratings from server so they're available without opening PvP window.
        -- Skip in PvP instance: data hasn't changed and the request is superfluous.
        if not enteringPvP then
            C_Timer.After(2, function()
                RequestRatedInfo()  -- Requests 2v2, 3v3, Solo Shuffle, and Blitz ratings
            end)
        end
    elseif event == "QUEST_TURNED_IN" then
        -- After turning in quests (PvP dailies/weeklies)
        C_Timer.After(1, function()
            UpdateHonorDataStandalone()
            CheckHonorWarnings()
            PVPHUB_RefreshUI()
        end)
    elseif event == "CURRENCY_TRANSFER_SUCCESS" then
        -- Honor was successfully transferred between characters.
        -- Use the official API to get the completed transaction details.
        C_Timer.After(0.3, function()
            if not C_CurrencyInfo.FetchCurrencyTransferTransactions then return end
            local transactions = C_CurrencyInfo.FetchCurrencyTransferTransactions()
            if not transactions or #transactions == 0 then return end

            -- The most recent transaction is the last entry
            local tx = transactions[#transactions]
            if not tx then return end
            -- Only process Honor transfers (currency ID 1792)
            if tx.currencyType ~= 1792 then return end

            -- tx.quantityTransferred = amount the RECIPIENT receives (what was entered in dialog).
            -- The SENDER pays amount + fee. Fee is ~25% of the transfer amount.
            -- Use GetCostToTransferCurrency to get the exact total cost (amount + fee).
            local amount = tx.quantityTransferred
            if not amount or amount <= 0 then return end

            -- Get the exact total cost deducted from sender (amount + fee).
            -- Fall back to math.ceil(amount * 1.25) if the API is unavailable.
            local totalSenderCost
            if C_CurrencyInfo.GetCostToTransferCurrency then
                totalSenderCost = C_CurrencyInfo.GetCostToTransferCurrency(tx.currencyType, amount) or math.ceil(amount * 1.25)
            else
                totalSenderCost = math.ceil(amount * 1.25)
            end
            local fee = totalSenderCost - amount

            -- Find PVPHUB_DB keys by name only (realm-agnostic)
            local function FindCharKey(name)
                if not name or name == "" then return nil end
                local nameLower = name:lower()
                for key in pairs(PVPHUB_DB) do
                    local dbName = key:match("^([^%-]+)")
                    if dbName and dbName:lower() == nameLower then
                        return key
                    end
                end
                return nil
            end

            -- API provides both short name and full name (with realm); try both
            local senderKey = FindCharKey(tx.sourceCharacterName) or FindCharKey((tx.fullSourceCharacterName or ""):match("^([^%-]+)"))
            local recipientKey = FindCharKey(tx.destinationCharacterName) or FindCharKey((tx.fullDestinationCharacterName or ""):match("^([^%-]+)"))

            -- Sender loses: amount + fee (total cost)
            if senderKey and PVPHUB_DB[senderKey] then
                PVPHUB_DB[senderKey].honor = math.max(0, (PVPHUB_DB[senderKey].honor or 0) - totalSenderCost)
            end
            -- Recipient gains: amount (full requested amount, fee is paid by sender)
            if recipientKey and PVPHUB_DB[recipientKey] then
                PVPHUB_DB[recipientKey].honor = (PVPHUB_DB[recipientKey].honor or 0) + amount
            end

            -- Override with the exact API value for the currently logged-in character
            local currentKey = GetFullName()
            if currentKey then
                local honorInfo = C_CurrencyInfo.GetCurrencyInfo(1792)
                if honorInfo and PVPHUB_DB[currentKey] then
                    PVPHUB_DB[currentKey].honor = honorInfo.quantity or 0
                end
            end

            -- Confirm the transfer was registered, including fee info
            local senderName = tx.sourceCharacterName or "Unknown"
            local recipientName = tx.destinationCharacterName or "Unknown"

            local function GetClassColorStr(charKey)
                if charKey and PVPHUB_DB[charKey] and PVPHUB_DB[charKey].class then
                    local color = RAID_CLASS_COLORS[PVPHUB_DB[charKey].class]
                    if color and color.colorStr then return color.colorStr end
                end
                return "ff00ccff" -- fallback cyan
            end

            local senderColor = GetClassColorStr(senderKey)
            local recipientColor = GetClassColorStr(recipientKey)

            PVPHubPrint(string.format("|cffFFD700[Honor Transfer]|r |c%s%s|r transferred |cffFFD700%s|r Honor to |c%s%s|r. (|cffff6666%s Honor Fee|r)",
                senderColor, senderName, FormatNumber(amount), recipientColor, recipientName, FormatNumber(fee)))

            PVPHUB_RefreshUI()
            CheckHonorWarnings()
        end)
    end
    end) -- End pcall

    if not success then
        print("|cffff0000[PVPHUB Error]|r Event handler error: " .. tostring(errorMsg))
    end
end)

-- Main function called when clicking the addon compartment button
function PVPHUB_AddonCompartmentFunc(addonName, buttonName)
    if buttonName == "RightButton" then
        MenuUtil.CreateContextMenu(UIParent, function(ownerRegion, rootDescription)
            rootDescription:CreateTitle("PVPHUB")
            rootDescription:CreateButton("Open Main Window", function()
                SlashCmdList["PVPHUB"]("")
            end)
            if not PVPHUB_SETTINGS.disableStreamerMode then
                rootDescription:CreateButton("Open Streamer Window", function()
                    SlashCmdList["PVPHUB"]("compact")
                end)
            end
            rootDescription:CreateDivider()
            rootDescription:CreateButton("Open Settings", function()
                if not PVPHUB.window or not PVPHUB.window:IsShown() then
                    SlashCmdList["PVPHUB"]("")
                end
                -- Simulate clicking the Settings tab button
                C_Timer.After(0.05, function()
                    local settingsTab = PVPHUB.window
                        and PVPHUB.window.tabs
                        and PVPHUB.window.tabs["settings"]
                    if settingsTab and settingsTab.button then
                        settingsTab.button:Click()
                    end
                end)
            end)
        end)
    else
        SlashCmdList["PVPHUB"]("")
    end
end

-- Function called when hovering over the addon compartment button
function PVPHUB_AddonCompartmentFuncOnEnter(addonName, buttonName)
    -- Handle parameter mixup - sometimes addonName is the button object
    local actualButton = buttonName
    if type(addonName) == "table" and addonName.GetObjectType then
        actualButton = addonName
    end

    if not GameTooltip:IsForbidden() then
        GameTooltip:SetOwner(actualButton, "ANCHOR_LEFT")
        GameTooltip:SetText("PVPHUB", 1, 0.29, 0.29, 1)
        GameTooltip:AddLine("PvP Overview for all characters", 1, 1, 1, true)
        GameTooltip:AddLine(" ", 1, 1, 1, true)
        GameTooltip:AddLine("|cffFFD700Left-click:|r Open PVPHUB window", 0.7, 0.7, 0.7, true)
        GameTooltip:AddLine("|cffFFD700Right-click:|r Quick actions", 0.7, 0.7, 0.7, true)
        GameTooltip:Show()
    end
end

-- Function called when mouse leaves the addon compartment button
function PVPHUB_AddonCompartmentFuncOnLeave(addonName, buttonName)
    if not GameTooltip:IsForbidden() then
        GameTooltip:Hide()
    end
end

-- Register PVPHUB under Options > AddOns (Settings.RegisterAddOnCategory)
local optionsPanelRegistered = false
local function RegisterOptionsPanel()
    if optionsPanelRegistered then return end
    if not Settings or not Settings.RegisterCanvasLayoutCategory then return end
    optionsPanelRegistered = true

    local panel = CreateFrame("Frame")
    panel.name = "PVPHUB"

    local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", 16, -16)
    title:SetText("PVPHUB")

    local desc = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    desc:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -8)
    desc:SetPoint("RIGHT", panel, "RIGHT", -16, 0)
    desc:SetJustifyH("LEFT")
    desc:SetText("PvP overview and tracking for all your characters.")

    local openButton = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    openButton:SetSize(160, 24)
    openButton:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -16)
    openButton:SetText("Open PVP Hub")
    openButton:SetScript("OnClick", function()
        -- Close Options first: PVPHUB's window is Escape-closable (UISpecialFrames),
        -- and leaving Options open behind it means one Escape press closes both.
        if SettingsPanel and SettingsPanel:IsShown() then
            HideUIPanel(SettingsPanel)
        end
        SlashCmdList["PVPHUB"]("")
    end)

    local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
    category.ID = panel.name
    Settings.RegisterAddOnCategory(category)
    PVPHUB.optionsCategory = category
end

-- Ensure addon compartment registration on load
local registrationAttempted = false
local function RegisterAddonCompartment()
    -- Prevent multiple registrations
    if registrationAttempted then return end
    registrationAttempted = true
    
    -- Make sure the functions are globally accessible
    _G["PVPHUB_AddonCompartmentFunc"] = PVPHUB_AddonCompartmentFunc
    _G["PVPHUB_AddonCompartmentFuncOnEnter"] = PVPHUB_AddonCompartmentFuncOnEnter
    _G["PVPHUB_AddonCompartmentFuncOnLeave"] = PVPHUB_AddonCompartmentFuncOnLeave
    
    -- LibStub, LibDataBroker and LibDBIcon ship in the release zip (.pkgmeta
    -- externals). Without them (a bare git checkout and no other addon loading
    -- them) there is simply no minimap button. The stand-ins that used to
    -- cover that case only wrote LibDataBroker_PVPHUB / LibDBIcon_PVPHUB
    -- globals that nothing reads.
    -- IMPORTANT: never assign a stand-in to _G.LibStub. A real LibStub that
    -- loads later (from another addon) checks `LibStub.minor < LIBSTUB_MINOR`
    -- during its own setup; a stand-in without .minor makes that throw and
    -- breaks every other addon that depends on it.
    local function GetLib(major)
        return LibStub and LibStub(major, true)
    end

    -- Create LibDataBroker data object
    local LDB = GetLib("LibDataBroker-1.1")
    if LDB then
        local dataObj = LDB:NewDataObject("PVPHUB", {
            type = "launcher",
            text = "PVPHUB",
            icon = "Interface\\AddOns\\PVPHUB\\media\\PVPHUB.png",
            OnClick = function(clickedframe, button)
                SlashCmdList["PVPHUB"]("")
            end,
            OnTooltipShow = function(tooltip)
                tooltip:AddLine("PVPHUB", 1, 0.29, 0.29)
                tooltip:AddLine("PvP Overview for all characters", 1, 1, 1)
                tooltip:AddLine(" ")
                tooltip:AddLine("|cffFFD700Click:|r Open PVPHUB window", 0.7, 0.7, 0.7)
            end
        })
        
        -- Ensure minimap settings exist (backward compatibility)
        PVPHUB_SETTINGS.minimap = PVPHUB_SETTINGS.minimap or {
            hide = false,
            minimapPos = 220,  -- Default position angle around minimap
            radius = 80        -- Default distance from minimap center
        }
        
        -- Store data object for later use
        PVPHUB.dataObj = dataObj
        
        -- Register with LibDBIcon using saved minimap settings, with retry in
        -- case the library loads after us.
        --
        -- Registering twice is what actually caused conflicts, so this simply
        -- doesn't: if the name is already registered, there is nothing to do.
        -- (The old code called LDBIcon.Hide here under a comment claiming to
        -- unregister, then re-registered on top of it.) Visibility is left to
        -- LibDBIcon, which already honours the `hide` field in the saved
        -- settings table we hand it.
        local function TryRegisterIcon()
            local LDBIcon = GetLib("LibDBIcon-1.0")
            if not LDBIcon then return false end

            if not LDBIcon:IsRegistered("PVPHUB") then
                LDBIcon:Register("PVPHUB", dataObj, PVPHUB_SETTINGS.minimap)
            end

            PVPHUB.LDBIcon = LDBIcon
            return true
        end
        
        -- Try to register immediately
        if not TryRegisterIcon() then
            -- If failed, retry after a short delay (LibDBIcon might load later)
            C_Timer.After(1, function()
                if not TryRegisterIcon() then
                    -- Final retry after 3 seconds
                    C_Timer.After(2, TryRegisterIcon)
                end
            end)
        end
    end

    -- The addon compartment entry itself comes from the TOC
    -- (## AddonCompartmentFunc), so nothing else needs registering here.
end

-- Register after addon loaded (simplified to prevent multiple registrations)
local compartmentFrame = CreateFrame("Frame")
compartmentFrame:RegisterEvent("ADDON_LOADED")
compartmentFrame:SetScript("OnEvent", function(self, event, addonName)
    -- Protect against addon conflicts and taint issues (mirrors PVPHUB.frame's
    -- main handler) so one bad event doesn't spam Lua errors.
    local success, errorMsg = pcall(function()
    if event == "ADDON_LOADED" and addonName == "PVPHUB" then
        RegisterAddonCompartment()
        RegisterOptionsPanel()

        -- There used to be a C_Timer.NewTicker(30, ...) here that re-showed the
        -- minimap icon every 30 seconds for the entire session. It was never
        -- cancelled, and it fought anyone who hid the button through a
        -- different addon: LibDBIcon owns that visibility, and re-asserting it
        -- on a loop overrode the player's own choice. LibDBIcon already honours
        -- the `hide` field in the settings table passed to Register, so nothing
        -- needs to poll.

        -- Unregister to prevent multiple calls
        self:UnregisterEvent("ADDON_LOADED")
        self:SetScript("OnEvent", nil)
    end
    end) -- End pcall

    if not success then
        print("|cffff0000[PVPHUB Error]|r Event handler error: " .. tostring(errorMsg))
    end
end)


-- PVPHUB's dialogs, shown by PVPHUB.ShowDialog (modules/ui_kit.lua) in its
-- own frame. Not Blizzard's StaticPopupDialogs: StaticPopup_Show from an
-- addon taints the shared popup frames, and the guild window then got
-- blocked ("PVPHUB tried to call IsUserOAuthed()").
PVPHUB.Dialogs = PVPHUB.Dialogs or {}

-- Confirms /pvphub restore <n>. text is a plain "%s" since the actual
-- message (character count, reset reason, age) is built once in the
-- command handler and passed as a single arg, rather than relying on
-- the dialog's 2-argument %s substitution for 3 values.
PVPHUB.Dialogs["PVPHUB_RESTORE_LAST_WIPE"] = {
    text = "%s",
    button1 = "Yes, Restore It",
    button2 = "Cancel",
    OnAccept = function()
        local plan = PVPHUB._pendingWipeRestorePlan
        PVPHUB._pendingWipeRestorePlan = nil
        if plan then
            local filled, recreated = ApplyArchivePlan(plan)
            RebuildHiddenSet()
            if recreated > 0 then
                PVPHubPrint(string.format(
                    "|cff00ff00[PVPHUB]|r Restored: %d character(s) brought back, %d filled in.",
                    recreated, filled))
            else
                PVPHubPrint(string.format(
                    "|cff00ff00[PVPHUB]|r Restored season data for %d character(s).", filled))
            end
            RefreshAllWindows()
        end
    end,
    OnCancel = function()
        PVPHUB._pendingWipeRestorePlan = nil
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog for confirming reset all data
PVPHUB.Dialogs["PVPHUB_RESET_ALL_DATA"] = {
    text = "RESET ALL CHARACTER DATA\n\nThis will permanently delete ALL character PvP data including ratings, honor, conquest, and currencies, and reset PVPHUB's settings (window size, position, theme and columns are kept).\n\n|cffFF0000This action cannot be undone!|r\n\nYour interface reloads afterwards. Are you sure you want to continue?",
    button1 = "Yes, Reset Everything",
    button2 = "Cancel",
    OnAccept = function()
        SnapshotWipeBackup("Reset All Data")
        -- Clear all character data
        PVPHUB_DB = {}
        PVPHUB_IGNORED = {}
        
        -- Reset settings to defaults but keep window preferences
        local windowSize = PVPHUB_SETTINGS.windowSize
        local windowPos = PVPHUB_SETTINGS.windowPos
        local windowScale = PVPHUB_SETTINGS.windowScale
        local windowOpacity = PVPHUB_SETTINGS.windowOpacity
        local colorTheme = PVPHUB_SETTINGS.colorTheme
        local visibleColumns = PVPHUB_SETTINGS.visibleColumns
        local minimap = PVPHUB_SETTINGS.minimap
        local mainWindow = PVPHUB_SETTINGS.mainWindow
        local disableHonorWarnings = PVPHUB_SETTINGS.disableHonorWarnings
        
        PVPHUB_SETTINGS = {
            sortKey = "highestRating",
            compactSortKey = "highestRating",
            colorTheme = colorTheme or "RED",
            visibleColumns = visibleColumns or {
                character = true, honor = true, conquest = true, bloodstones = true,
                bloodytokens = true, rating2v2 = true, rating3v3 = true,
                ratingShuffle = true, ratingBlitz = true, ratingRBG = true, delete = true
            },
            windowSize = windowSize,
            windowPos = windowPos,
            windowScale = windowScale or 1.0,
            windowOpacity = windowOpacity or 0.95,
            minimap = minimap or {
                hide = false,
                minimapPos = 220,
                radius = 80
            },
            currentTab = "data",
            mainWindow = mainWindow or {},
            disableHonorWarnings = disableHonorWarnings or false
        }

        -- Reload, so every part of PVPHUB starts over with its defaults: the
        -- table above only has the window's, the rest (queue timer, Streamer
        -- Mode, ...) is filled in as the addon loads. Without the reload
        -- their settings broke ("attempt to index field 'queueTimer'") and
        -- their menus stayed empty until the next /reload.
        PVPHubPrint("|cffff0000[PVPHUB]|r All character data has been reset. Reloading...")
        ReloadUI()
    end,
    OnCancel = function()
        -- Do nothing - user cancelled
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog for reload UI prompt
PVPHUB.Dialogs["PVPHUB_RELOAD_UI"] = {
    text = "Match history setting changed.\n\nReload UI to apply changes?",
    button1 = "Reload UI",
    button2 = "Later",
    OnAccept = function()
        ReloadUI()
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog for editing character notes
PVPHUB.Dialogs["PVPHUB_EDIT_NOTE"] = {
    text = "Character Note:",
    button1 = "Save",
    button2 = "Cancel",
    button3 = "Clear Note",
    hasEditBox = true,
    maxLetters = 50,
    -- The character arrives as ShowDialog's data argument, which the
    -- dialog already has when OnShow runs. It used to be assigned to the
    -- dialog after the show call returned, too late for OnShow, so the box
    -- was prefilled with the note of whichever character the shared dialog
    -- frame had last been opened for, and saving wrote that note to the new one.
    OnShow = function(self, data)
        local charKey = data or self.data
        if not charKey then return end
        local editBox = self.EditBox or self.editBox
        local note = PVPHUB_DB[charKey] and PVPHUB_DB[charKey].note or ""
        editBox:SetText(note)
        editBox:SetFocus()
        editBox:HighlightText()

        -- Add character name to dialog (the text region is "Text" since 11.x)
        local charData = PVPHUB_DB[charKey]
        local textRegion = self.Text or self.text
        if charData and textRegion then
            local class = charData.class or "PRIEST"
            local color = RAID_CLASS_COLORS[class] or NORMAL_FONT_COLOR
            local displayName = charKey:match("^([^%-]+)")
            textRegion:SetFormattedText("Set note for |c%s%s|r:", color.colorStr or "ffffffff", displayName)
        end
    end,
    OnAccept = function(self, data)
        local charKey = data or self.data
        if not charKey then return end
        local note = (self.EditBox or self.editBox):GetText()

        if not PVPHUB_DB[charKey] then
            PVPHUB_DB[charKey] = {}
        end
        
        PVPHUB_DB[charKey].note = note ~= "" and note or nil
        
        -- Refresh UI
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        
        if note ~= "" then
            PVPHubPrint("|cffff0000[PVPHUB]|r Note saved: " .. note)
        else
            PVPHubPrint("|cffff0000[PVPHUB]|r Note cleared")
        end
    end,
    OnAlt = function(self, data)
        -- Clear Note button
        local charKey = data or self.data
        if charKey and PVPHUB_DB[charKey] then
            PVPHUB_DB[charKey].note = nil
        end
        
        -- Refresh UI
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        
        PVPHubPrint("|cffff0000[PVPHUB]|r Note cleared")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog: add/create a new character group
PVPHUB.Dialogs["PVPHUB_ADD_GROUP"] = {
    text = "Enter group name:",
    button1 = "Create",
    button2 = "Cancel",
    hasEditBox = true,
    enterClicksFirstButton = true,
    OnShow = function(self)
        local eb = self.editBox or self.EditBox
        if not eb then return end
        eb:SetText("")
        eb:SetFocus()
    end,
    OnAccept = function(self)
        local eb = self.editBox or self.EditBox
        local groupName = eb and eb:GetText():match("^%s*(.-)%s*$") or ""
        if groupName == "" then return end
        if not PVPHUB_SETTINGS.characterGroups then
            PVPHUB_SETTINGS.characterGroups = {
                groups = {{name = "No Group", characters = {}, collapsed = false, isDefault = true}},
                enabled = false
            }
        end
        local groups = PVPHUB_SETTINGS.characterGroups.groups
        for _, g in ipairs(groups) do
            if g.name == groupName then return end
        end
        if not PVPHUB_SETTINGS.characterGroups.enabled then
            PVPHUB_SETTINGS.characterGroups.enabled = true
        end
        table.insert(groups, {name = groupName, characters = {}, collapsed = false})
        if PVPHUB.window and PVPHUB.window.UpdateContent then PVPHUB.window:UpdateContent() end
        if PVPHUB.groupMgmtWindow and PVPHUB.groupMgmtWindow:IsShown() then PVPHUB.groupMgmtWindow:UpdateContent() end
        PVPHubPrint("|cff00ff00[PVPHUB]|r Group '" .. groupName .. "' created!")
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}
PVPHUB.Dialogs["PVPHUB_CREATE_GROUP"] = PVPHUB.Dialogs["PVPHUB_ADD_GROUP"]

-- Dialog: rename a group — caller sets PVPHUB._renameGroupCtx = { groupIndex, groupName }
PVPHUB.Dialogs["PVPHUB_RENAME_GROUP"] = {
    text = "Rename group:",
    button1 = "Rename",
    button2 = "Cancel",
    hasEditBox = true,
    enterClicksFirstButton = true,
    OnShow = function(self)
        local ctx = PVPHUB._renameGroupCtx
        local eb = self.editBox or self.EditBox
        if not eb then return end
        eb:SetText(ctx and ctx.groupName or "")
        eb:SetFocus()
        eb:HighlightText()
    end,
    OnAccept = function(self)
        local ctx = PVPHUB._renameGroupCtx
        if not ctx then return end
        local eb = self.editBox or self.EditBox
        local newName = eb and eb:GetText():match("^%s*(.-)%s*$") or ""
        if newName == "" then return end
        local groups = PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.groups
        if groups then
            for _, g in ipairs(groups) do
                if g.name ~= ctx.groupName and g.name == newName then return end
            end
            if groups[ctx.groupIndex] then groups[ctx.groupIndex].name = newName end
        end
        if PVPHUB.window and PVPHUB.window.UpdateContent then PVPHUB.window:UpdateContent() end
        if PVPHUB.groupMgmtWindow and PVPHUB.groupMgmtWindow:IsShown() then PVPHUB.groupMgmtWindow:UpdateContent() end
        PVPHUB._renameGroupCtx = nil
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog: delete a group — caller sets PVPHUB._deleteGroupCtx = { groupIndex } and updates .text
PVPHUB.Dialogs["PVPHUB_DELETE_GROUP"] = {
    text = "Delete this group?\n\nCharacters will be moved to No Group.",
    button1 = "Delete",
    button2 = "Cancel",
    OnAccept = function()
        local ctx = PVPHUB._deleteGroupCtx
        if not ctx then return end
        local groups = PVPHUB_SETTINGS.characterGroups and PVPHUB_SETTINGS.characterGroups.groups
        if not groups or not groups[ctx.groupIndex] then return end
        for _, char in ipairs(groups[ctx.groupIndex].characters) do
            table.insert(groups[1].characters, char)
        end
        table.remove(groups, ctx.groupIndex)
        if PVPHUB.window and PVPHUB.window.UpdateContent then PVPHUB.window:UpdateContent() end
        if PVPHUB.groupMgmtWindow and PVPHUB.groupMgmtWindow:IsShown() then PVPHUB.groupMgmtWindow:UpdateContent() end
        PVPHUB._deleteGroupCtx = nil
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Dialog: delete a character — caller sets PVPHUB._deleteCharCtx = charName and updates .text
PVPHUB.Dialogs["PVPHUB_DELETE_CHARACTER"] = {
    text = "Delete this character? This action cannot be undone!",
    button1 = "Delete",
    button2 = "Cancel",
    OnAccept = function()
        local charToDelete = PVPHUB._deleteCharCtx
        if not charToDelete then return end
        if PVPHUB_DB[charToDelete] then
            PVPHUB_DB[charToDelete] = nil
            collectgarbage("collect")
        end
        if PVPHUB_SETTINGS.hiddenChars and PVPHUB_SETTINGS.hiddenChars[charToDelete] then
            PVPHUB_SETTINGS.hiddenChars[charToDelete] = nil
        end
        if PVPHUB_SETTINGS.compactMode and PVPHUB_SETTINGS.compactMode.selectedChars then
            PVPHUB_SETTINGS.compactMode.selectedChars[charToDelete] = nil
        end
        if PVPHUB_SETTINGS.mainWindow and PVPHUB_SETTINGS.mainWindow.pinnedCharacter == charToDelete then
            PVPHUB_SETTINGS.mainWindow.pinnedCharacter = nil
        end
        if PVPHUB.window and PVPHUB.window.UpdateContent then PVPHUB.window:UpdateContent() end
        if PVPHUB.mainWindow and PVPHUB.mainWindow.UpdateContent then PVPHUB.mainWindow:UpdateContent() end
        if PVPHUB.compactWindow and PVPHUB.UpdateCompactWindow then PVPHUB:UpdateCompactWindow() end
        if PVPHUB.hiddenCharsWindow and PVPHUB.hiddenCharsWindow:IsVisible() and PVPHUB.hiddenCharsWindow.UpdateContent then
            PVPHUB.hiddenCharsWindow:UpdateContent()
        end
        PVPHubPrint("|cff00ff00[PVPHUB]|r Character |cff4da6ff" .. charToDelete .. "|r has been permanently deleted.")
        PVPHUB._deleteCharCtx = nil
    end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Slash Commands for Hidden Characters Management
SLASH_PVPHUBHIDE1 = "/pvphide"
SLASH_PVPHUBHIDE2 = "/pvphubhide"
SlashCmdList["PVPHUBHIDE"] = function(msg)
    local args = {strsplit(" ", msg)}
    local command = args[1] and args[1]:lower() or ""
    
    if command == "" or command == "show" or command == "manage" then
        -- Default action: show the management window
        ShowHiddenCharactersWindow()
    elseif command == "list" then
        local hiddenChars = GetHiddenCharactersList()
        if #hiddenChars == 0 then
            PVPHubPrint("|cff00ff00[PVPHUB]|r No characters are currently hidden.")
        else
            PVPHubPrint("|cff00ff00[PVPHUB]|r Hidden characters:")
            for _, charKey in ipairs(hiddenChars) do
                PVPHubPrint("  - " .. charKey)
            end
        end
    elseif command == "unhide" then
        local charKey = args[2]
        if charKey then
            if UnhideCharacter(charKey) then
                -- Success message is already printed in UnhideCharacter function
            else
                PVPHubPrint("|cffff0000[PVPHUB]|r Character '" .. charKey .. "' was not hidden.")
            end
        else
            PVPHubPrint("|cffff0000[PVPHUB]|r Usage: /pvphide unhide <character-server>")
            PVPHubPrint("|cffff0000[PVPHUB]|r Example: /pvphide unhide Typeshi-BurningLegion")
        end
    elseif command == "clear" then
        PVPHUB_SETTINGS.hiddenCharacters = {}
        hiddenCharSet = {}
        PVPHubPrint("|cff00ff00[PVPHUB]|r All characters are now visible again.")
        
        -- Force immediate UI refresh
        if PVPHUB.window and PVPHUB.window.UpdateContent then
            PVPHUB.window:UpdateContent()
        end
        if PVPHUB.compactWindow and PVPHUB.UpdateCompactWindow then
            PVPHUB:UpdateCompactWindow()
        end
        
        -- Update hidden characters window if it's open
        if PVPHUB.hiddenCharsWindow and PVPHUB.hiddenCharsWindow:IsVisible() and PVPHUB.hiddenCharsWindow.UpdateContent then
            PVPHUB.hiddenCharsWindow.UpdateContent()
        end
    else
        PVPHubPrint("|cff00ff00[PVPHUB]|r Hidden Characters Management:")
        PVPHubPrint("  |cffffffff/pvphide|r - Open hidden characters management window")
        PVPHubPrint("  |cffffffff/pvphide list|r - Show all hidden characters in chat")
        PVPHubPrint("  |cffffffff/pvphide unhide <character-server>|r - Unhide a specific character")
        PVPHubPrint("  |cffffffff/pvphide clear|r - Unhide all characters")
        PVPHubPrint("  |cffffffff|r")
        PVPHubPrint("  |cffccccccTo hide a character: Right-click on the character name in PVPHUB|r")
    end
end
