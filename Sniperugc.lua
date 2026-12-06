-- Ghost Detect Codes v1.1
-- Novidades da v1.1:
--  * Pede o token do Discord numa janela e guarda em ghost_token.txt (nao pede de novo)
--  * Checa o executor: sem request/http_request da Kick com a explicacao
--  * Avisa (console + notificacao + janela) quando nao consegue coletar codigos
--  * OCR com a URL da imagem codificada (links do Discord agora sao assinados)

local VERSION = "v1.1"

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local LocalPlayer = Players.LocalPlayer

local CONFIG = {
    USER_TOKEN = "", -- preenchido na hora de rodar (janela ou arquivo)
    TOKEN_FILE = "ghost_token.txt",
    CHANNEL_ID = "1362922809474416651",
    CREATOR_USER_ID = "1063282739094245496",
    CHECK_INTERVAL = 10,
    MIN_CODE_LENGTH = 6,
    MAX_CODE_LENGTH = 100,
    ENABLED = true,
    OCR_ENABLED = true,
    OCR_API_KEY = "helloworld", -- troque por uma chave gratis em ocr.space/ocrapi/freekey
    MAX_FAILURES = 3, -- falhas seguidas ate avisar que nao esta coletando
    KICK_IF_UNSUPPORTED = true -- Kick se o executor nao tiver request/http_request
}

local State = {
    alerts = {},
    problem = nil
}
local lastNotified = {}

local function trim(s)
    return s and s:match("^%s*(.-)%s*$") or ""
end

-- Avisa no console, em notificacao do Roblox e na janela do script.
-- "key" evita repetir o mesmo aviso mais de uma vez por minuto.
local function notify(msg, level, key)
    level = level or "info"
    key = key or msg

    local now = os.time()
    if lastNotified[key] and now - lastNotified[key] < 60 then
        return
    end
    lastNotified[key] = now

    warn("[GhostDetectCodes] " .. msg)

    table.insert(State.alerts, 1, { text = msg, level = level })
    while #State.alerts > 3 do
        table.remove(State.alerts)
    end

    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = "Ghost Detect Codes",
            Text = msg,
            Duration = 6
        })
    end)
end

-- Funcoes do executor
local requestFunc
if type(syn) == "table" and type(syn.request) == "function" then
    requestFunc = syn.request
elseif type(http_request) == "function" then
    requestFunc = http_request
elseif type(request) == "function" then
    requestFunc = request
end

local canFiles = type(writefile) == "function"
    and type(readfile) == "function"
    and type(isfile) == "function"

local function discordRequest(url, method, body, tokenOverride)
    local token = tokenOverride or CONFIG.USER_TOKEN
    if not token or token == "" then
        return nil, "token ausente"
    end
    if not requestFunc then
        return nil, "executor sem request"
    end

    local headers = {
        ["Authorization"] = token,
        ["User-Agent"] = "GhostDetectCodes/1.0",
        ["Content-Type"] = "application/json"
    }

    local bodyStr
    if body then
        if type(body) == "table" then
            bodyStr = HttpService:JSONEncode(body)
        else
            bodyStr = tostring(body)
        end
    end

    local ok, res = pcall(function()
        return requestFunc({
            Url = url,
            Method = method or "GET",
            Headers = headers,
            Body = bodyStr
        })
    end)

    if not ok then
        return nil, tostring(res)
    end
    if type(res) ~= "table" then
        return nil, "sem resposta do executor"
    end

    return res
end

-- ===== Token: validar, salvar e carregar =====

local function sanitizeToken(s)
    s = tostring(s or "")
    s = s:gsub("%s", "")
    s = s:gsub("[\"']", "")
    return s
end

-- true = valido | false, motivo = invalido | nil, motivo = nao deu pra saber
local function validateToken(token)
    local res, err = discordRequest("https://discord.com/api/v9/users/@me", "GET", nil, token)
    if not res then
        return nil, "sem resposta: " .. tostring(err)
    end

    local code = res.StatusCode
    if code == 200 then
        return true
    elseif code == 401 then
        return false, "401 - token inválido ou expirado"
    elseif code == 429 then
        return nil, "429 - limite do Discord, tente em instantes"
    end

    return nil, "HTTP " .. tostring(code)
end

local function saveToken(token)
    if not canFiles then
        notify("Seu executor não tem writefile: o token NÃO foi salvo em arquivo.", "warn", "arquivo")
        return false
    end

    local ok, err = pcall(writefile, CONFIG.TOKEN_FILE, token)
    if not ok then
        notify("Não consegui salvar " .. CONFIG.TOKEN_FILE .. ": " .. tostring(err), "warn", "arquivo")
        return false
    end

    return true
end

-- Procura o token em getgenv().GHOST_TOKEN e depois no arquivo
local function loadToken()
    if type(getgenv) == "function" then
        local fromEnv = getgenv().GHOST_TOKEN
        if type(fromEnv) == "string" and sanitizeToken(fromEnv) ~= "" then
            return sanitizeToken(fromEnv), "getgenv"
        end
    end

    if canFiles then
        local okExists, exists = pcall(isfile, CONFIG.TOKEN_FILE)
        if okExists and exists then
            local okRead, content = pcall(readfile, CONFIG.TOKEN_FILE)
            if okRead then
                local token = sanitizeToken(content)
                if token ~= "" then
                    return token, "arquivo"
                end
            end
        end
    end

    return nil
end

local function clearSavedToken()
    if type(getgenv) == "function" then
        getgenv().GHOST_TOKEN = nil
    end

    if canFiles then
        if type(delfile) == "function" then
            pcall(delfile, CONFIG.TOKEN_FILE)
        else
            pcall(writefile, CONFIG.TOKEN_FILE, "")
        end
    end
end

-- ===== Deteccao de codigos =====

local function isLikelyCode(s)
    s = trim(s)
    if #s < CONFIG.MIN_CODE_LENGTH or #s > CONFIG.MAX_CODE_LENGTH then
        return false
    end

    if not s:find(" ") and s:find("%a") and s:find("%d") then
        return true
    end

    if s:match("^%d+$") and #s >= CONFIG.MIN_CODE_LENGTH then
        return true
    end

    -- Verificar padrões comuns de códigos
    if s:match("^[%w]+%-[%w]+$") or s:match("^[%w]+_[%w]+$") then
        return true
    end

    return false
end

local function detectAnyCode(text)
    text = trim(text or "")
    if text == "" then
        return nil
    end

    if not text:find("%s") and isLikelyCode(text) then
        return text
    end

    for lang, code in text:gmatch("```(%w*)%s*([%s%S]-)```") do
        code = trim(code)
        if isLikelyCode(code) then
            return code
        end
    end

    for quoted in text:gmatch('"([^"]+)"') do
        if isLikelyCode(quoted) then
            return quoted
        end
    end

    for quoted in text:gmatch("'([^']+)'") do
        if isLikelyCode(quoted) then
            return quoted
        end
    end

    for line in text:gmatch("[^\r\n]+") do
        line = trim(line)
        if isLikelyCode(line) then
            return line
        end
    end

    return nil
end

-- ===== OCR =====

-- Devolve o texto da imagem, ou nil + motivo
local function runOcr(imageUrl)
    -- A URL do anexo tem ?ex=...&is=...&hm=..., entao precisa ser codificada
    local apiUrl = "https://api.ocr.space/parse/imageurl?apikey=" .. CONFIG.OCR_API_KEY
        .. "&url=" .. HttpService:UrlEncode(imageUrl)

    local ok, response = pcall(function()
        return requestFunc({
            Url = apiUrl,
            Method = "GET"
        })
    end)

    if not ok then
        return nil, "falha na requisição (" .. tostring(response) .. ")"
    end
    if type(response) ~= "table" then
        return nil, "sem resposta do OCR"
    end

    if response.StatusCode ~= 200 then
        local hint = ""
        if response.StatusCode == 403 or response.StatusCode == 429 then
            hint = " - limite da chave do OCR, use uma chave própria em OCR_API_KEY"
        end
        return nil, "HTTP " .. tostring(response.StatusCode) .. hint
    end

    local okJson, data = pcall(function()
        return HttpService:JSONDecode(response.Body)
    end)

    if not okJson or type(data) ~= "table" then
        return nil, "resposta inválida do OCR"
    end

    if data.IsErroredOnProcessing then
        local msg = data.ErrorMessage
        if type(msg) == "table" then
            msg = table.concat(msg, "; ")
        end
        return nil, tostring(msg or "erro no processamento")
    end

    if not data.ParsedResults or #data.ParsedResults == 0 then
        return nil, "OCR sem resultado"
    end

    return data.ParsedResults[1].ParsedText
end

-- Função principal para extrair texto de imagens
local function extractTextFromImage(imageUrl)
    if not CONFIG.OCR_ENABLED then
        return nil
    end

    warn("[GhostDetectCodes] Tentando OCR na imagem: " .. imageUrl)

    local extractedText, reason = runOcr(imageUrl)
    if extractedText then
        warn("[GhostDetectCodes] Texto extraído: " .. extractedText:sub(1, 50) .. "...")
        return extractedText
    end

    notify("Não consegui ler uma imagem com OCR: " .. tostring(reason), "warn", "ocr")
    return nil
end

local function checkImageAttachments(message)
    if not CONFIG.OCR_ENABLED or not message.attachments or #message.attachments == 0 then
        return nil
    end

    for _, attachment in ipairs(message.attachments) do
        if attachment.content_type and attachment.content_type:find("image/") and attachment.url then
            warn("[GhostDetectCodes] Processando imagem: " .. attachment.url)

            local extractedText = extractTextFromImage(attachment.url)
            if extractedText then
                local code = detectAnyCode(extractedText)
                if code then
                    warn("[GhostDetectCodes] Código encontrado na imagem: " .. code)
                    return code
                end
            end
        end
    end

    return nil
end

-- ===== Resgate =====

local processedMessages = {}
local processedCodes = {}
local detectedCodesList = {}

local function redeemCode(code)
    code = trim(code)

    local events = ReplicatedStorage:FindFirstChild("Events")
    local remote = events and events:FindFirstChild("UGCCodesRemoteFunction")
    if not remote then
        notify("UGCCodesRemoteFunction sumiu do jogo, não consegui resgatar " .. code, "error", "remote")
        return false
    end

    local args = {
        {
            ["Action"] = "RedeemCode",
            ["Code"] = code
        }
    }

    local success, result = pcall(function()
        return remote:InvokeServer(unpack(args))
    end)

    if success then
        -- "success" so quer dizer que a chamada nao deu erro; a resposta mostra o que o jogo disse
        local info = result
        if type(result) == "table" then
            local okJson, encoded = pcall(function()
                return HttpService:JSONEncode(result)
            end)
            info = okJson and encoded or "(tabela)"
        end
        warn("[GhostDetectCodes] Resposta do jogo para " .. code .. ": " .. tostring(info):sub(1, 200))
        return true
    else
        notify("Falha ao resgatar " .. code .. ": " .. tostring(result), "error", "resgate-" .. code)
        return false
    end
end

local function handleDetectedCode(messageId, code, source)
    code = trim(code)
    if not code or #code < CONFIG.MIN_CODE_LENGTH then
        return false
    end

    if processedCodes[code] then
        warn("[GhostDetectCodes] Código já processado: " .. code)
        return false
    end

    processedCodes[code] = true
    table.insert(detectedCodesList, 1, {
        code = code,
        source = source or "text",
        time = os.time()
    })

    if #detectedCodesList > 20 then
        table.remove(detectedCodesList, 21)
    end

    return redeemCode(code)
end

-- ===== Monitoramento do Discord =====

local lastMessageId = nil

local function processMessages(messages)
    for i = #messages, 1, -1 do
        local message = messages[i]
        if message and message.id and message.author and
           tostring(message.author.id) == tostring(CONFIG.CREATOR_USER_ID) then

            if not processedMessages[message.id] then
                processedMessages[message.id] = true

                -- Verificar texto da mensagem
                if message.content and message.content ~= "" then
                    local detected = detectAnyCode(message.content)
                    if detected then
                        handleDetectedCode(message.id, detected, "text")
                    end
                end

                -- Verificar anexos de imagem
                if CONFIG.OCR_ENABLED then
                    local imageCode = checkImageAttachments(message)
                    if imageCode then
                        handleDetectedCode(message.id, imageCode, "image")
                    end
                end
            end
        end
    end
end

-- Roda ate acontecer algo que precisa de acao:
--   "token" = o Discord recusou o token (401)
--   "fatal" = sem acesso ao canal (403) ou canal inexistente (404)
local function startMonitoring()
    local failures = 0
    local hadProblem = false

    while true do
        if not CONFIG.ENABLED then
            task.wait(CONFIG.CHECK_INTERVAL)
            continue
        end

        local url = "https://discord.com/api/v9/channels/" .. CONFIG.CHANNEL_ID .. "/messages?limit=10"
        if lastMessageId and lastMessageId ~= "" then
            url = url .. "&after=" .. lastMessageId
        end

        local waitTime = CONFIG.CHECK_INTERVAL
        local problem = nil
        local success = false

        local response, reqErr = discordRequest(url, "GET")
        if not response then
            problem = "falha na requisição (" .. tostring(reqErr) .. ")"
        else
            local status = response.StatusCode

            if status == 200 then
                local ok, messages = pcall(function()
                    return HttpService:JSONDecode(response.Body)
                end)

                if not ok or type(messages) ~= "table" then
                    problem = "resposta inválida do Discord"
                else
                    success = true
                    if #messages > 0 then
                        processMessages(messages)
                        lastMessageId = messages[1] and messages[1].id
                    end
                end
            elseif status == 401 then
                return "token"
            elseif status == 403 then
                notify("Sem permissão para ler o canal (403). Confira se sua conta está no servidor.", "error", "fatal")
                return "fatal"
            elseif status == 404 then
                notify("Canal não encontrado (404). Confira o CHANNEL_ID.", "error", "fatal")
                return "fatal"
            elseif status == 429 then
                local retry = 30
                pcall(function()
                    local data = HttpService:JSONDecode(response.Body)
                    if data and tonumber(data.retry_after) then
                        retry = math.max(tonumber(data.retry_after), 5)
                    end
                end)
                notify("O Discord pediu pra esperar (429). Aguardando " .. math.ceil(retry) .. "s.", "warn", "ratelimit")
                waitTime = retry
            else
                problem = "o Discord respondeu HTTP " .. tostring(status)
            end
        end

        if success then
            failures = 0
            State.problem = nil
            if hadProblem then
                hadProblem = false
                notify("Voltei a coletar normalmente.", "info", "recuperou")
            end
        elseif problem then
            failures = failures + 1
            if failures >= CONFIG.MAX_FAILURES then
                State.problem = problem
                hadProblem = true
                notify("Não estou conseguindo coletar códigos: " .. problem .. " (" .. failures .. " falhas seguidas)", "error", "coleta")
                waitTime = math.min(CONFIG.CHECK_INTERVAL * 2 ^ (failures - CONFIG.MAX_FAILURES + 1), 60)
            else
                warn("[GhostDetectCodes] " .. problem .. " (tentativa " .. failures .. "/" .. CONFIG.MAX_FAILURES .. ")")
            end
        end

        task.wait(waitTime)
    end
end

-- ===== Interface =====

-- Tenta CoreGui, depois gethui, depois PlayerGui
local function getGuiParent()
    local okCore, coreGui = pcall(function()
        return game:GetService("CoreGui")
    end)

    if okCore and coreGui then
        local okTest = pcall(function()
            local f = Instance.new("Folder")
            f.Parent = coreGui
            f:Destroy()
        end)
        if okTest then
            return coreGui
        end
    end

    if type(gethui) == "function" then
        local okHui, hui = pcall(gethui)
        if okHui and hui then
            return hui
        end
    end

    return Players.LocalPlayer:WaitForChild("PlayerGui")
end

local launch -- definida mais abaixo (usada pelos botoes)

-- Janela que pede o token. onToken(token) e chamada quando o token for aceito.
local function promptForToken(onToken, reason)
    local gui = Instance.new("ScreenGui")
    gui.Name = "GhostDetectCodesToken"
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 10
    gui.Parent = getGuiParent()

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 350, 0, 200)
    frame.Position = UDim2.new(0, 20, 0, 20)
    frame.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
    frame.BorderColor3 = Color3.fromRGB(60, 60, 60)
    frame.BorderSizePixel = 1
    frame.Active = true
    frame.Draggable = true
    frame.Parent = gui

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, 0, 0, 28)
    title.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
    title.TextColor3 = Color3.fromRGB(220, 220, 220)
    title.Text = "Token do Discord"
    title.Font = Enum.Font.Code
    title.TextSize = 14
    title.Parent = frame

    local info = Instance.new("TextLabel")
    info.Size = UDim2.new(1, -10, 0, 45)
    info.Position = UDim2.new(0, 5, 0, 33)
    info.BackgroundTransparency = 1
    info.TextWrapped = true
    info.TextXAlignment = Enum.TextXAlignment.Left
    info.TextYAlignment = Enum.TextYAlignment.Top
    info.TextColor3 = Color3.fromRGB(180, 180, 180)
    info.Font = Enum.Font.Code
    info.TextSize = 12
    if canFiles then
        info.Text = "Cole o token da sua conta do Discord. Ele será salvo em "
            .. CONFIG.TOKEN_FILE .. " (texto puro) e não será pedido de novo."
    else
        info.Text = "Cole o token da sua conta do Discord. Seu executor não tem writefile, então o token NÃO será salvo."
    end
    info.Parent = frame

    local box = Instance.new("TextBox")
    box.Size = UDim2.new(1, -10, 0, 28)
    box.Position = UDim2.new(0, 5, 0, 82)
    box.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
    box.TextColor3 = Color3.fromRGB(230, 230, 230)
    box.PlaceholderText = "Cole o token aqui"
    box.PlaceholderColor3 = Color3.fromRGB(120, 120, 120)
    box.Text = ""
    box.ClearTextOnFocus = false
    box.TextXAlignment = Enum.TextXAlignment.Left
    box.Font = Enum.Font.Code
    box.TextSize = 12
    box.Parent = frame

    local err = Instance.new("TextLabel")
    err.Size = UDim2.new(1, -10, 0, 40)
    err.Position = UDim2.new(0, 5, 0, 114)
    err.BackgroundTransparency = 1
    err.TextWrapped = true
    err.TextXAlignment = Enum.TextXAlignment.Left
    err.TextYAlignment = Enum.TextYAlignment.Top
    err.TextColor3 = Color3.fromRGB(255, 120, 120)
    err.Font = Enum.Font.Code
    err.TextSize = 12
    err.Text = reason or ""
    err.Parent = frame

    local button = Instance.new("TextButton")
    button.Size = UDim2.new(1, -10, 0, 32)
    button.Position = UDim2.new(0, 5, 0, 160)
    button.Text = "SALVAR E INICIAR"
    button.Font = Enum.Font.Code
    button.TextSize = 13
    button.Parent = frame

    local busy = false
    local function submit()
        if busy then
            return
        end

        local token = sanitizeToken(box.Text)
        if token == "" then
            err.Text = "Cole o token primeiro."
            return
        end

        busy = true
        err.TextColor3 = Color3.fromRGB(180, 180, 180)
        err.Text = "Validando token..."

        task.spawn(function()
            local valid, why = validateToken(token)
            if valid == false then
                err.TextColor3 = Color3.fromRGB(255, 120, 120)
                err.Text = "Token recusado: " .. tostring(why)
                busy = false
                return
            end

            if valid == nil then
                notify("Não consegui validar o token agora (" .. tostring(why) .. "). Iniciando mesmo assim.", "warn", "validacao")
            end

            saveToken(token)
            gui:Destroy()
            onToken(token)
        end)
    end

    button.MouseButton1Click:Connect(submit)
    box.FocusLost:Connect(function(enterPressed)
        if enterPressed then
            submit()
        end
    end)

    return gui
end

local function createUI()
    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "GhostDetectCodesUI"
    screenGui.ResetOnSpawn = false
    screenGui.Parent = getGuiParent()

    local frame = Instance.new("Frame")
    frame.Size = UDim2.new(0, 350, 0, 300)
    frame.Position = UDim2.new(0, 20, 0, 20)
    frame.BackgroundColor3 = Color3.fromRGB(25, 25, 25)
    frame.BorderColor3 = Color3.fromRGB(60, 60, 60)
    frame.BorderSizePixel = 1
    frame.Active = true
    frame.Draggable = true
    frame.Parent = screenGui

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, 0, 0, 28)
    title.BackgroundColor3 = Color3.fromRGB(35, 35, 35)
    title.TextColor3 = Color3.fromRGB(220, 220, 220)
    title.Text = "Ghost Detect Codes " .. VERSION
    title.Font = Enum.Font.Code
    title.TextSize = 14
    title.Parent = frame

    local list = Instance.new("ScrollingFrame")
    list.Size = UDim2.new(1, -10, 1, -110)
    list.Position = UDim2.new(0, 5, 0, 35)
    list.BackgroundTransparency = 1
    list.ScrollBarThickness = 6
    list.AutomaticCanvasSize = Enum.AutomaticSize.Y
    list.Parent = frame

    local uiListLayout = Instance.new("UIListLayout")
    uiListLayout.SortOrder = Enum.SortOrder.LayoutOrder
    uiListLayout.Parent = list

    -- Botão para ativar/desativar detecção de texto
    local toggleButton = Instance.new("TextButton")
    toggleButton.Size = UDim2.new(0.5, -10, 0, 25)
    toggleButton.Position = UDim2.new(0, 5, 1, -80)
    toggleButton.Text = CONFIG.ENABLED and "DISABLE" or "ENABLE"
    toggleButton.Font = Enum.Font.Code
    toggleButton.TextSize = 12
    toggleButton.Parent = frame

    toggleButton.MouseButton1Click:Connect(function()
        CONFIG.ENABLED = not CONFIG.ENABLED
        toggleButton.Text = CONFIG.ENABLED and "DISABLE" or "ENABLE"
    end)

    -- Botão para ativar/desativar OCR em imagens
    local ocrToggleButton = Instance.new("TextButton")
    ocrToggleButton.Size = UDim2.new(0.5, -10, 0, 25)
    ocrToggleButton.Position = UDim2.new(0.5, 5, 1, -80)
    ocrToggleButton.Text = CONFIG.OCR_ENABLED and "OCR: ON" or "OCR: OFF"
    ocrToggleButton.Font = Enum.Font.Code
    ocrToggleButton.TextSize = 12
    ocrToggleButton.Parent = frame

    ocrToggleButton.MouseButton1Click:Connect(function()
        CONFIG.OCR_ENABLED = not CONFIG.OCR_ENABLED
        ocrToggleButton.Text = CONFIG.OCR_ENABLED and "OCR: ON" or "OCR: OFF"
    end)

    local status = Instance.new("TextLabel")
    status.Size = UDim2.new(1, -10, 0, 25)
    status.Position = UDim2.new(0, 5, 1, -50)
    status.BackgroundTransparency = 1
    status.TextXAlignment = Enum.TextXAlignment.Left
    status.TextColor3 = Color3.fromRGB(180, 180, 180)
    status.TextSize = 12
    status.Font = Enum.Font.Code
    status.Parent = frame

    local clearButton = Instance.new("TextButton")
    clearButton.Size = UDim2.new(0.5, -10, 0, 25)
    clearButton.Position = UDim2.new(0, 5, 1, -25)
    clearButton.Text = "CLEAR LIST"
    clearButton.Font = Enum.Font.Code
    clearButton.TextSize = 12
    clearButton.Parent = frame

    clearButton.MouseButton1Click:Connect(function()
        detectedCodesList = {}
        processedCodes = {}
        State.alerts = {}
    end)

    -- Botão para trocar o token
    local tokenButton = Instance.new("TextButton")
    tokenButton.Size = UDim2.new(0.5, -10, 0, 25)
    tokenButton.Position = UDim2.new(0.5, 5, 1, -25)
    tokenButton.Text = "TROCAR TOKEN"
    tokenButton.Font = Enum.Font.Code
    tokenButton.TextSize = 12
    tokenButton.Parent = frame

    tokenButton.MouseButton1Click:Connect(function()
        promptForToken(launch)
    end)

    task.spawn(function()
        while true do
            for _, child in ipairs(list:GetChildren()) do
                if child:IsA("TextLabel") then
                    child:Destroy()
                end
            end

            local order = 0

            -- Avisos primeiro (vermelho = erro, amarelo = aviso, azul = info)
            for _, alert in ipairs(State.alerts) do
                order = order + 1
                local lbl = Instance.new("TextLabel")
                lbl.Size = UDim2.new(1, 0, 0, 18)
                lbl.AutomaticSize = Enum.AutomaticSize.Y
                lbl.LayoutOrder = order
                lbl.TextWrapped = true
                lbl.BackgroundTransparency = 1
                lbl.Font = Enum.Font.Code
                lbl.TextSize = 12
                lbl.TextXAlignment = Enum.TextXAlignment.Left
                if alert.level == "error" then
                    lbl.Text = "[ERRO] " .. alert.text
                    lbl.TextColor3 = Color3.fromRGB(255, 100, 100)
                elseif alert.level == "warn" then
                    lbl.Text = "[AVISO] " .. alert.text
                    lbl.TextColor3 = Color3.fromRGB(255, 200, 80)
                else
                    lbl.Text = "[INFO] " .. alert.text
                    lbl.TextColor3 = Color3.fromRGB(120, 200, 255)
                end
                lbl.Parent = list
            end

            for i, codeData in ipairs(detectedCodesList) do
                order = order + 1
                local lbl = Instance.new("TextLabel")
                lbl.Size = UDim2.new(1, 0, 0, 18)
                lbl.LayoutOrder = order
                lbl.Text = codeData.code .. " (" .. codeData.source .. ")"
                lbl.TextColor3 = Color3.fromRGB(200, 200, 200)
                lbl.BackgroundTransparency = 1
                lbl.Font = Enum.Font.Code
                lbl.TextSize = 12
                lbl.TextXAlignment = Enum.TextXAlignment.Left
                lbl.Parent = list
            end

            if CONFIG.USER_TOKEN == "" then
                status.Text = "Status: aguardando token"
            else
                status.Text = "Status: " .. (CONFIG.ENABLED and "ON" or "OFF") ..
                              " | OCR: " .. (CONFIG.OCR_ENABLED and "ON" or "OFF") ..
                              " | Codes: " .. #detectedCodesList ..
                              (State.problem and " | ERRO" or "")
            end
            task.wait(1)
        end
    end)

    return screenGui
end

-- ===== Inicio =====

local monitorRunning = false

launch = function(token)
    CONFIG.USER_TOKEN = token
    State.problem = nil

    if monitorRunning then
        return
    end
    monitorRunning = true

    task.spawn(function()
        local reason = startMonitoring()
        monitorRunning = false

        if reason == "token" then
            CONFIG.USER_TOKEN = ""
            clearSavedToken()
            notify("Token inválido ou expirado (401). Cole um novo token.", "error", "token")
            promptForToken(launch, "Token inválido ou expirado. Cole um novo.")
        end
    end)
end

local function startSession()
    local token, source = loadToken()

    if token then
        local valid, why = validateToken(token)

        if valid == false then
            notify("O token salvo não funciona (" .. tostring(why) .. ").", "error", "token")
            clearSavedToken()
            promptForToken(launch, "Token salvo recusado. Cole um novo.")
            return
        end

        if valid == nil then
            notify("Não consegui validar o token agora (" .. tostring(why) .. "). Iniciando mesmo assim.", "warn", "validacao")
        end

        warn("[GhostDetectCodes] Token carregado (" .. tostring(source) .. ").")
        launch(token)
        return
    end

    promptForToken(launch)
end

local function main()
    -- 1) O executor precisa ter uma função de request
    if not requestFunc then
        local msg = "Seu executor não tem request/http_request (necessário pra ler o Discord)."
        notify(msg, "error", "executor")
        if CONFIG.KICK_IF_UNSUPPORTED and LocalPlayer then
            task.wait(1)
            LocalPlayer:Kick("Ghost Detect Codes: " .. msg)
        end
        return
    end

    if not canFiles then
        warn("[GhostDetectCodes] Executor sem readfile/writefile/isfile: o token não será guardado em arquivo.")
    end

    -- 2) O jogo precisa ter o Remote dos códigos
    local events = ReplicatedStorage:WaitForChild("Events", 10)
    local remote = events and events:WaitForChild("UGCCodesRemoteFunction", 10)
    if not remote then
        notify("UGCCodesRemoteFunction não encontrado. Você está no jogo certo? Script não iniciado.", "error", "remote")
        return
    end

    warn("[GhostDetectCodes] " .. VERSION .. " iniciando...")
    createUI()
    task.spawn(startSession)
end

main()
