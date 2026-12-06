local HttpService = game:GetService("HttpService")

local CONFIG = {
    USER_TOKEN = "",
    CHANNEL_ID = "1362922809474416651",
    CREATOR_USER_ID = "1063282739094245496",
    CHECK_INTERVAL = 10,
    MIN_CODE_LENGTH = 6,
    MAX_CODE_LENGTH = 100,
    ENABLED = true,
    OCR_ENABLED = true,
    OCR_SERVICE = "free" 
}

local requestFunc
if syn and syn.request then
    requestFunc = syn.request
elseif http_request then
    requestFunc = http_request
elseif request then
    requestFunc = request
else
    warn("[GhostDetectCodes] No request function available!")
    requestFunc = function() return {StatusCode = 0} end
end

local function discordRequest(url, method, body)
    if not CONFIG.USER_TOKEN or CONFIG.USER_TOKEN == "" then 
        warn("[GhostDetectCodes] USER_TOKEN missing")
        return nil 
    end
    
    local headers = {
        ["Authorization"] = CONFIG.USER_TOKEN,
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
        warn("[GhostDetectCodes] Request failed: " .. tostring(res))
        return nil 
    end
    
    return res
end

local function trim(s)
    return s and s:match("^%s*(.-)%s*$") or ""
end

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


local function freeOcrService(imageUrl)
    local apiUrl = "https://api.ocr.space/parse/imageurl?apikey=helloworld&url=" .. imageUrl
    local response = requestFunc({
        Url = apiUrl,
        Method = "GET"
    })
    
    if not response or response.StatusCode ~= 200 then
        return nil
    end
    
    local ok, data = pcall(function()
        return HttpService:JSONDecode(response.Body)
    end)
    
    if not ok or not data or not data.ParsedResults or #data.ParsedResults == 0 then
        return nil
    end
    
    return data.ParsedResults[1].ParsedText
end

-- Serviço profissional de OCR (requer API key)
local function ocrSpaceService(imageUrl)
    local apiUrl = "https://api.ocr.space/parse/imageurl"
    local apiKey = "K89947296388957" -- Chave de exemplo (pode não funcionar)
    
    local response = requestFunc({
        Url = apiUrl .. "?apikey=" .. apiKey .. "&url=" .. imageUrl,
        Method = "GET"
    })
    
    if not response or response.StatusCode ~= 200 then
        return nil
    end
    
    local ok, data = pcall(function()
        return HttpService:JSONDecode(response.Body)
    end)
    
    if not ok or not data or not data.ParsedResults or #data.ParsedResults == 0 then
        return nil
    end
    
    return data.ParsedResults[1].ParsedText
end

-- Função principal para extrair texto de imagens
local function extractTextFromImage(imageUrl)
    if not CONFIG.OCR_ENABLED then
        return nil
    end
    
    warn("[GhostDetectCodes] Tentando OCR na imagem: " .. imageUrl)
    
    local extractedText
    if CONFIG.OCR_SERVICE == "ocrspace" then
        extractedText = ocrSpaceService(imageUrl)
    else
        extractedText = freeOcrService(imageUrl)
    end
    
    if extractedText then
        warn("[GhostDetectCodes] Texto extraído: " .. extractedText:sub(1, 50) .. "...")
        return extractedText
    end
    
    return nil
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

local processedMessages = {}
local processedCodes = {}
local detectedCodesList = {}

local function redeemCode(code)
    code = trim(code)
    
    local replicatedStorage = game:GetService("ReplicatedStorage")
    if not replicatedStorage:FindFirstChild("Events") or 
       not replicatedStorage.Events:FindFirstChild("UGCCodesRemoteFunction") then
        warn("[GhostDetectCodes] UGCCodesRemoteFunction not found!")
        return false
    end
    
    local args = {
        {
            ["Action"] = "RedeemCode",
            ["Code"] = code
        }
    }
    
    local success, result = pcall(function()
        return replicatedStorage.Events.UGCCodesRemoteFunction:InvokeServer(unpack(args))
    end)
    
    if success then
        warn("[GhostDetectCodes] Código resgatado com sucesso: " .. code)
        return true
    else
        warn("[GhostDetectCodes] Failed to redeem code " .. code .. ": " .. tostring(result))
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

local lastMessageId = nil
local function startMonitoring()
    while true do
        if not CONFIG.ENABLED then
            task.wait(CONFIG.CHECK_INTERVAL)
            continue
        end

        local url = "https://discord.com/api/v9/channels/" .. CONFIG.CHANNEL_ID .. "/messages?limit=10"
        if lastMessageId and lastMessageId ~= "" then
            url = url .. "&after=" .. lastMessageId
        end

        local response = discordRequest(url, "GET")
        if not response then
            task.wait(CONFIG.CHECK_INTERVAL)
            continue
        end

        if response.StatusCode ~= 200 then
            if response.StatusCode == 429 then
                warn("[GhostDetectCodes] Rate limited, waiting 30 seconds")
                task.wait(30)
            else
                task.wait(CONFIG.CHECK_INTERVAL)
            end
            continue
        end

        local ok, messages = pcall(function() 
            return HttpService:JSONDecode(response.Body) 
        end)
        
        if not ok or type(messages) ~= "table" then
            warn("[GhostDetectCodes] Failed to parse messages")
            task.wait(CONFIG.CHECK_INTERVAL)
            continue
        end

        if #messages == 0 then
            task.wait(CONFIG.CHECK_INTERVAL)
            continue
        end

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

        lastMessageId = messages[1] and messages[1].id
        task.wait(CONFIG.CHECK_INTERVAL)
    end
end

local function createUI()
    local screenGui = Instance.new("ScreenGui")
    screenGui.Name = "GhostDetectCodesUI"
    screenGui.ResetOnSpawn = false
    screenGui.Parent = game:GetService("CoreGui") or game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")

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
    title.Text = "Ghost Detect Codes"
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
    clearButton.Size = UDim2.new(1, -10, 0, 25)
    clearButton.Position = UDim2.new(0, 5, 1, -25)
    clearButton.Text = "CLEAR LIST"
    clearButton.Font = Enum.Font.Code
    clearButton.TextSize = 12
    clearButton.Parent = frame
    
    clearButton.MouseButton1Click:Connect(function()
        detectedCodesList = {}
        processedCodes = {}
    end)

    spawn(function()
        while true do
            for _, child in ipairs(list:GetChildren()) do
                if child:IsA("TextLabel") then
                    child:Destroy()
                end
            end
            
            for i, codeData in ipairs(detectedCodesList) do
                local lbl = Instance.new("TextLabel")
                lbl.Size = UDim2.new(1, 0, 0, 18)
                lbl.Text = codeData.code .. " (" .. codeData.source .. ")"
                lbl.TextColor3 = Color3.fromRGB(200, 200, 200)
                lbl.BackgroundTransparency = 1
                lbl.Font = Enum.Font.Code
                lbl.TextSize = 12
                lbl.TextXAlignment = Enum.TextXAlignment.Left
                lbl.Parent = list
            end
            
            status.Text = "Status: " .. (CONFIG.ENABLED and "ON" or "OFF") .. 
                         " | OCR: " .. (CONFIG.OCR_ENABLED and "ON" or "OFF") .. 
                         " | Codes: " .. #detectedCodesList
            task.wait(1)
        end
    end)

    return screenGui
end

if game:GetService("ReplicatedStorage"):FindFirstChild("Events") and
   game:GetService("ReplicatedStorage").Events:FindFirstChild("UGCCodesRemoteFunction") then
    warn("[GhostDetectCodes] Iniciando monitoramento...")
    createUI()
    spawn(startMonitoring)
else
    warn("[GhostDetectCodes] UGCCodesRemoteFunction not found. Script not started.")
end
