-- DuoRP : réglages de WoW sur l'iPhone Duo (Slashplayed).
--
-- 1. Chat. Passe le chat en style « messagerie instantanée » : la barre de saisie reste affichée sous
--    le chat, un tap dessus lui donne le focus, et SPKeyboard (l'add-on de Slashplayed) le dit à Henge X,
--    qui ouvre alors le clavier de l'iPhone. En style classique, il faut passer par la bulle du chat puis
--    « Dire ». Ce réglage appartient au compte (le serveur le garde) : DuoRP le met à chaque connexion sur
--    l'iPhone et remet le style d'avant à la déconnexion, pour que le Mac garde le sien.
--
-- 2. Manette. Si aucun bouton de la manette n'a d'action, applique les raccourcis par défaut de
--    ConsolePort pour la manette active (interagir, menu du jeu, sacs, barres d'action). Ne touche ni
--    aux raccourcis clavier ni à des raccourcis manette déjà définis. Hors combat seulement, où le jeu
--    interdit de modifier les raccourcis.

local PREFIX = "|cff7890aaDuoRP|r : "
local function say(msg) DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. msg) end

local PAD_BUTTONS = {
    "PAD1", "PAD2", "PAD3", "PAD4", "PAD5", "PAD6",
    "PADDUP", "PADDDOWN", "PADDLEFT", "PADDRIGHT",
    "PADLSHOULDER", "PADRSHOULDER", "PADLTRIGGER", "PADRTRIGGER",
    "PADFORWARD", "PADBACK",
}

local function hasPadBindings()
    for _, key in ipairs(PAD_BUTTONS) do
        local action = GetBindingAction(key)
        if action and action ~= "" then return true end
    end
    return false
end

-- true : plus rien à faire. false : réessayer (combat, raccourcis pas encore chargés).
local function applyGamepadPreset()
    if InCombatLockdown() then return false end
    if hasPadBindings() then return true end
    if not (ConsolePort and ConsolePort.DB) then
        say("ConsolePort n'est pas chargé : les boutons de la manette restent sans action.")
        return true
    end
    local device = ConsolePort:DB("Gamepad/Active")
    if type(device) ~= "table" or not device.ApplyPresetBindings then
        say("ConsolePort n'a pas de manette choisie : tape /cp pour la choisir.")
        return true
    end
    local set = GetCurrentBindingSet()
    if set ~= Enum.BindingSet.Account and set ~= Enum.BindingSet.Character then return false end
    local ok, err = pcall(device.ApplyPresetBindings, device, set)
    if ok then
        say(("raccourcis manette appliqués (profil %s)."):format(tostring(device.Name)))
    else
        say("échec des raccourcis manette : " .. tostring(err))
    end
    return true
end

local state = "waiting" -- waiting, pending, done
local function tryPreset()
    if state == "done" then return end
    state = applyGamepadPreset() and "done" or "pending"
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("PLAYER_REGEN_ENABLED")
frame:RegisterEvent("UPDATE_BINDINGS")
frame:RegisterEvent("PLAYER_LOGOUT")
frame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGOUT" then
        -- Le style d'avant pour les autres ordinateurs (le Mac), à moins qu'il ait été changé en jeu.
        if DuoRPDB and DuoRPDB.previousStyle and GetCVar("chatStyle") == "im" then
            SetCVar("chatStyle", DuoRPDB.previousStyle)
        end
        return
    end
    if event == "PLAYER_ENTERING_WORLD" then
        DuoRPDB = DuoRPDB or {}
        local current = GetCVar("chatStyle")
        if current ~= "im" then
            DuoRPDB.previousStyle = current
            SetCVar("chatStyle", "im")
        end
        if not DuoRPDB.chatStyleSet then
            DuoRPDB.chatStyleSet = true
            say("chat en style messagerie instantanée : touche la barre sous le chat pour écrire.")
        end
        if state == "waiting" then
            -- ConsolePort choisit sa manette au chargement : on lui laisse quelques secondes.
            C_Timer.After(3, tryPreset)
        end
    elseif state == "pending" then
        C_Timer.After(1, tryPreset)
    end
end)
