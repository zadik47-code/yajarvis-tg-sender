-- Плагин «Telegram и генерация картинок» для YaJarvis (Lua 5.4, api 1).
-- Отправляет текст через Telegram Bot API, а картинки генерирует через Pollinations AI.

local DEFAULT_TIMEOUT_MS = 7000
local MIN_TIMEOUT_MS = 2000
local MAX_TIMEOUT_MS = 15000
local DEFAULT_IMAGE_SIZE = 1024
local MIN_IMAGE_SIZE = 256
local MAX_IMAGE_SIZE = 1536
local MAX_TEXT_LEN = 4096
local MAX_CAPTION_LEN = 1024
local MAX_PROMPT_LEN = 800

local TELEGRAM_BASE = "https://api.telegram.org/bot"
local POLLINATIONS_BASE = "https://image.pollinations.ai/prompt/"

local cfg = {
  bot_token = "",
  chat_id = "",
  timeout_ms = DEFAULT_TIMEOUT_MS,
  image_size = DEFAULT_IMAGE_SIZE,
}

local DRAW_PREFIXES = {
  "сгенерируй изображение",
  "сгенерируй картинку",
  "сделай изображение",
  "сделай картинку",
  "создай изображение",
  "создай картинку",
  "нарисуй изображение",
  "нарисуй картинку",
  "нарисуй",
}

local TEXT_PREFIXES = {
  "отправь в телеграм",
  "скинь в телеграм",
  "пришли в телеграм",
  "напиши в телеграм",
  "отправь в телеграмм",
  "скинь в телеграмм",
  "пришли в телеграмм",
  "напиши в телеграмм",
  "отправь в телегу",
  "скинь в телегу",
  "пришли в телегу",
  "напиши в телегу",
  "отправь в тг",
  "скинь в тг",
  "пришли в тг",
  "напиши в тг",
  "в телеграм",
  "в телеграмм",
  "в телегу",
  "в тг",
}

local DRAW_TAIL_VERBS = { "скинь", "отправь", "пришли", "кинь", "перешли" }
local TELEGRAM_TAILS = { " в телеграм", " в телеграмм", " в телегу", " в тг" }

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize(raw)
  local s = tostring(raw or "")
  if type(jarvis) == "table" and type(jarvis.normalize) == "function" then
    return jarvis.normalize(s)
  end
  if type(jarvis) == "table" and type(jarvis.norm) == "function" then
    return jarvis.norm(s)
  end
  return trim(s)
end

local function set_status(text)
  if type(jarvis) == "table" and type(jarvis.status) == "function" then
    pcall(jarvis.status, text)
  end
end

local function utf8_len(s)
  local len = utf8.len(s)
  if len then return len end
  return #s
end

local function utf8_truncate(s, max_chars)
  s = tostring(s or "")
  local len = utf8.len(s)
  if not len then
    if #s <= max_chars then return s end
    return s:sub(1, max_chars)
  end
  if len <= max_chars then return s end
  local cut = utf8.offset(s, max_chars + 1)
  if not cut then return s end
  return s:sub(1, cut - 1)
end

local function replace_plain(s, needle, replacement)
  if not needle or needle == "" then return s end
  local parts = {}
  local start = 1
  while true do
    local i, j = s:find(needle, start, true)
    if not i then
      parts[#parts + 1] = s:sub(start)
      break
    end
    parts[#parts + 1] = s:sub(start, i - 1)
    parts[#parts + 1] = replacement
    start = j + 1
  end
  return table.concat(parts)
end

local function clean_error(err)
  local e = tostring(err or "")
  e = e:gsub("[\r\n]+stack traceback:.*$", "")
  e = e:gsub("^runtime error:%s*", "")
  if cfg.bot_token ~= "" then
    e = replace_plain(e, cfg.bot_token, "<token>")
  end
  e = e:gsub("/bot[^/%s]+", "/bot***")
  e = e:gsub("[%c]+", " ")
  e = e:gsub("%s+", " ")
  e = trim(e)
  if e == "" then e = "неизвестная ошибка" end
  return utf8_truncate(e, 160)
end

local function url_encode(s)
  if type(jarvis) == "table" and type(jarvis.urlencode) == "function" then
    local ok, encoded = pcall(jarvis.urlencode, tostring(s or ""))
    if ok and type(encoded) == "string" then return encoded end
  end
  local text = tostring(s or "")
  return (text:gsub("([^%w%-%._~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function random_seed()
  if type(jarvis) == "table" and type(jarvis.random) == "function" then
    local ok, value = pcall(jarvis.random, 100000, 999999999)
    if ok and type(value) == "number" then return math.floor(value) end
  end
  if type(jarvis) == "table" and type(jarvis.now) == "function" then
    local ok, now = pcall(jarvis.now)
    if ok and type(now) == "number" then
      math.randomseed(now % 2147483647)
    end
  end
  return math.random(100000, 999999)
end

local function apply_settings(settings)
  if type(settings) ~= "table" then return end
  if type(settings.bot_token) == "string" then
    cfg.bot_token = trim(settings.bot_token)
  elseif type(settings.bot_token) == "number" then
    cfg.bot_token = trim(tostring(settings.bot_token))
  end

  if settings.chat_id ~= nil then
    cfg.chat_id = trim(tostring(settings.chat_id))
  end

  if settings.timeout_ms ~= nil then
    local n = tonumber(settings.timeout_ms)
    if n and n == n and n % 1 == 0 and n >= MIN_TIMEOUT_MS and n <= MAX_TIMEOUT_MS then
      cfg.timeout_ms = math.floor(n)
    else
      cfg.timeout_ms = DEFAULT_TIMEOUT_MS
    end
  end

  if settings.image_size ~= nil then
    local n = tonumber(settings.image_size)
    if n and n == n and n % 1 == 0 and n >= MIN_IMAGE_SIZE and n <= MAX_IMAGE_SIZE then
      cfg.image_size = math.floor(n)
    else
      cfg.image_size = DEFAULT_IMAGE_SIZE
    end
  end
end

local function configured()
  if cfg.bot_token == "" or cfg.chat_id == "" then
    return false, "Не настроен Telegram: укажите bot_token и chat_id в настройках плагина."
  end
  local bot_id = cfg.bot_token:match("^(%d+):")
  if bot_id and cfg.chat_id == bot_id then
    return false, "chat_id совпадает с ID бота из токена. Укажите ваш личный ID от @userinfobot, а не ID бота или его username."
  end
  return true, nil
end

local function update_status()
  local ok = configured()
  if ok then
    set_status("Telegram: готов")
  else
    set_status("Telegram: укажите токен и chat_id")
  end
end

local function validate_photo_url(raw)
  local url = trim(raw)
  if url == "" then return nil, "Не указана ссылка на картинку." end
  if #url > 2048 then return nil, "Ссылка на картинку слишком длинная." end
  if url:find("%s") or url:find("%c") then
    return nil, "Ссылка содержит пробелы или управляющие символы."
  end
  local scheme = url:match("^([Hh][Tt][Tt][Pp][Ss]?)://")
  if not scheme then
    return nil, "Ссылка должна начинаться с http:// или https://."
  end
  local authority = url:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/?#]+)")
  if not authority or authority == "" then return nil, "В ссылке нет хоста." end
  if authority:find("@", 1, true) then
    return nil, "Логин и пароль в ссылке не поддерживаются."
  end
  return url, nil
end

local function message_id_from(data)
  if type(data) == "table" and type(data.result) == "table" then
    local id = data.result.message_id
    if type(id) == "number" then return id end
  end
  return nil
end

local function describe_network_error(err)
  local e = clean_error(err)
  local lower = e:lower()
  if lower:find("network_allow", 1, true) or lower:find("networkallow", 1, true)
      or e:find("запрещённый домен", 1, true) then
    return "домен не разрешён в network_allow"
  end
  if lower:find("timeout", 1, true) or lower:find("timed out", 1, true)
      or e:find("прерван", 1, true) or e:find("время", 1, true) then
    return "превышено время ожидания"
  end
  if lower:find("certificate", 1, true) or e:find("сертификат", 1, true) then
    return "ошибка TLS-сертификата"
  end
  return e
end

local function telegram_error(status, data)
  local description = data and type(data.description) == "string" and data.description or ""
  local desc_l = description:lower()
  local code = data and tonumber(data.error_code) or status or 0

  if code == 401 or status == 401 or desc_l:find("unauthorized", 1, true) then
    return "Неверный токен Telegram-бота. Проверьте bot_token в настройках."
  end
  if desc_l:find("chat not found", 1, true) then
    return "Чат не найден. Проверьте chat_id и что бот добавлен в чат."
  end
  if desc_l:find("bot was blocked", 1, true) or desc_l:find("user is deactivated", 1, true) then
    return "Бот заблокирован получателем."
  end
  if desc_l:find("can't send messages to the bot", 1, true)
      or desc_l:find("can't send messages to bots", 1, true) then
    return "chat_id указывает на самого бота. Укажите ваш личный числовой ID от @userinfobot (не ID бота и не @username) или ID группы."
  end
  if desc_l:find("can't initiate conversation", 1, true)
      or desc_l:find("bot can't initiate", 1, true) then
    return "Сначала откройте бота в Telegram и нажмите Start."
  end
  if desc_l:find("not enough rights", 1, true)
      or desc_l:find("chat_admin_required", 1, true)
      or desc_l:find("not enough rights to send", 1, true) then
    return "У бота нет прав писать в этот чат."
  end
  if code == 429 or status == 429 or desc_l:find("too many requests", 1, true) then
    local retry = data and type(data.parameters) == "table"
      and tonumber(data.parameters.retry_after) or nil
    if retry and retry > 0 then
      return string.format("Telegram просит подождать %d с: слишком много запросов.", math.floor(retry))
    end
    return "Telegram временно ограничил запросы. Попробуйте позже."
  end
  if desc_l:find("wrong file identifier", 1, true)
      or desc_l:find("failed to get http url content", 1, true)
      or desc_l:find("wrong type of the web page content", 1, true)
      or desc_l:find("wrong http url", 1, true) then
    return "Telegram не смог загрузить картинку по ссылке."
  end
  if desc_l:find("message is too long", 1, true) then
    return "Текст длиннее 4096 символов."
  end
  if desc_l:find("caption is too long", 1, true) then
    return "Подпись длиннее 1024 символов."
  end
  if code == 413 or status == 413 then
    return "Файл слишком большой для Telegram."
  end
  local msg = description ~= "" and description or ("HTTP " .. tostring(status or 0))
  return "Telegram вернул ошибку: " .. utf8_truncate(clean_error(msg), 140)
end

local function parse_telegram_response(ok, res)
  if not ok then
    local reason = describe_network_error(res)
    if reason == "превышено время ожидания" then
      return nil, "Telegram не ответил: превышено время ожидания. Включите VPN для плагинов: "
        .. "Подключения → VPN → «Через VPN» → «Плагины» или «Telegram и генерация картинок»."
    end
    return nil, "Не удалось связаться с Telegram API. Проверьте интернет и VPN для плагинов: "
      .. reason
  end
  if type(res) ~= "table" then
    return nil, "Некорректный ответ Telegram."
  end
  local status = tonumber(res.status) or 0
  local data = nil
  if type(res.body) == "string" and res.body ~= "" then
    local ok_dec, decoded = pcall(jarvis.json.decode, res.body)
    if ok_dec and type(decoded) == "table" then data = decoded end
  end
  local success = (res.ok == true or (status >= 200 and status < 300))
    and (not data or data.ok ~= false)
  if success then
    return data or { ok = true }, nil
  end
  return nil, telegram_error(status, data)
end

local function telegram_json(method, payload)
  local url = TELEGRAM_BASE .. cfg.bot_token .. "/" .. method
  local ok_enc, body = pcall(jarvis.json.encode, payload)
  if not ok_enc then
    return nil, "Не удалось подготовить запрос к Telegram."
  end
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = body,
    timeout_ms = cfg.timeout_ms,
  })
  return parse_telegram_response(ok, res)
end

local function telegram_multipart(method, parts)
  local url = TELEGRAM_BASE .. cfg.bot_token .. "/" .. method
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    multipart = parts,
    timeout_ms = cfg.timeout_ms,
  })
  return parse_telegram_response(ok, res)
end

local function send_text(raw)
  local text = raw
  if type(text) ~= "string" then text = tostring(text or "") end
  text = trim(text)
  if text == "" then
    return { ok = false, error = "empty_text", text = "Нечего отправлять в Telegram." }
  end
  if utf8_len(text) > MAX_TEXT_LEN then
    return { ok = false, error = "too_long", text = "Текст для Telegram длиннее 4096 символов." }
  end
  local ok, err = configured()
  if not ok then
    return { ok = false, error = "not_configured", text = err }
  end
  local data, terr = telegram_json("sendMessage", {
    chat_id = cfg.chat_id,
    text = text,
  })
  if not data then
    set_status("Telegram: ошибка")
    return { ok = false, error = "telegram_error", text = terr }
  end
  set_status("Telegram: отправлено")
  return {
    ok = true,
    text = "Отправил в Telegram.",
    message_id = message_id_from(data),
  }
end

local function send_photo_url(raw_url, caption)
  local url, url_err = validate_photo_url(raw_url)
  if not url then
    return { ok = false, error = "invalid_url", text = url_err }
  end
  local ok, err = configured()
  if not ok then
    return { ok = false, error = "not_configured", text = err }
  end
  local cap = caption ~= nil and trim(tostring(caption)) or ""
  cap = utf8_truncate(cap, MAX_CAPTION_LEN)
  local payload = {
    chat_id = cfg.chat_id,
    photo = url,
  }
  if cap ~= "" then payload.caption = cap end
  local data, terr = telegram_json("sendPhoto", payload)
  if not data then
    set_status("Telegram: ошибка")
    return { ok = false, error = "telegram_error", text = terr, url = url }
  end
  set_status("Telegram: картинка отправлена")
  return {
    ok = true,
    text = "Картинку отправил.",
    message_id = message_id_from(data),
    url = url,
  }
end

local function build_pollinations_url(prompt)
  local size = cfg.image_size
  return string.format(
    "%s%s?width=%d&height=%d&nologo=true&seed=%d",
    POLLINATIONS_BASE,
    url_encode(prompt),
    size,
    size,
    random_seed()
  )
end

local function image_type_from_base64(b64)
  if b64:sub(1, 4) == "/9j/" then
    return "image/jpeg", "photo.jpg"
  end
  if b64:sub(1, 8) == "iVBORw0K" then
    return "image/png", "photo.png"
  end
  if b64:sub(1, 4) == "UklG" then
    return "image/webp", "photo.webp"
  end
  if b64:sub(1, 6) == "R0lGOD" then
    return "image/gif", "photo.gif"
  end
  return nil, nil
end

local function fetch_pollinations(prompt)
  local url = build_pollinations_url(prompt)
  local image_timeout = math.min(10000, math.max(2000, 18000 - cfg.timeout_ms))
  local ok, res = pcall(jarvis.fetch, url, {
    method = "GET",
    timeout_ms = image_timeout,
    response_encoding = "base64",
  })
  if not ok then
    return nil, url, "network",
      "Не удалось связаться с сервисом рисования: " .. describe_network_error(res)
  end
  if type(res) ~= "table" then
    return nil, url, "bad_response", "Некорректный ответ сервиса рисования."
  end
  local status = tonumber(res.status) or 0
  if status == 402 or status == 429 then
    return nil, url, "rate_limit",
      "Бесплатный лимит Pollinations исчерпан: не чаще 1 картинки в 45 секунд. Попробуйте позже."
  end
  if status == 503 then
    return nil, url, "busy",
      "Pollinations сейчас перегружен. Попробуйте ещё раз через несколько секунд."
  end
  if res.ok ~= true or status ~= 200 then
    return nil, url, "http", "Сервис рисования вернул HTTP " .. tostring(status) .. "."
  end
  local b64 = res.body_base64
  if type(b64) ~= "string" or b64 == "" then
    return nil, url, "empty", "Сервис рисования вернул пустой ответ."
  end
  local content_type, filename = image_type_from_base64(b64)
  if not content_type then
    return nil, url, "not_image", "Сервис рисования вернул не изображение."
  end
  return {
    url = url,
    body_base64 = b64,
    content_type = content_type,
    filename = filename,
  }, url, nil, nil
end

local function send_generated(raw_prompt, caption)
  local prompt = trim(tostring(raw_prompt or ""))
  if prompt == "" then
    return { ok = false, error = "empty_prompt", text = "Что именно нарисовать?" }
  end
  prompt = utf8_truncate(prompt, MAX_PROMPT_LEN)
  local ok, err = configured()
  if not ok then
    return { ok = false, error = "not_configured", text = err }
  end

  local cap = caption ~= nil and trim(tostring(caption)) or ""
  if cap == "" then
    cap = "Нарисовано по запросу: " .. prompt
  end
  cap = utf8_truncate(cap, MAX_CAPTION_LEN)

  local image, url, code, gen_err = fetch_pollinations(prompt)
  if image then
    local parts = {
      { name = "chat_id", value = cfg.chat_id },
      { name = "caption", value = cap },
      {
        name = "photo",
        filename = image.filename,
        content_type = image.content_type,
        data_base64 = image.body_base64,
      },
    }
    local data, terr = telegram_multipart("sendPhoto", parts)
    if not data then
      set_status("Telegram: ошибка")
      return { ok = false, error = "telegram_error", text = terr, url = url }
    end
    set_status("Telegram: картинка отправлена")
    return {
      ok = true,
      text = "Нарисовал и отправил в Telegram.",
      message_id = message_id_from(data),
      url = url,
      via = "upload",
      prompt = prompt,
    }
  end

  -- Если Pollinations не отдал картинку напрямую (лимит, перегрузка или сеть),
  -- пробуем отправить ссылку в Telegram: её загрузит уже сервер Telegram.
  local payload = {
    chat_id = cfg.chat_id,
    photo = url,
    caption = cap,
  }
  local data, terr = telegram_json("sendPhoto", payload)
  if data then
    set_status("Telegram: картинка отправлена")
    return {
      ok = true,
      text = "Отправил картинку в Telegram.",
      message_id = message_id_from(data),
      url = url,
      via = "url_fallback",
      warning = gen_err,
      prompt = prompt,
    }
  end

  set_status("Telegram: ошибка")
  local text = gen_err or "Не удалось сгенерировать картинку."
  if terr and terr ~= "" then
    text = text .. " " .. terr
  end
  return {
    ok = false,
    error = code or "generate_failed",
    text = text,
    url = url,
    detail = terr,
    prompt = prompt,
  }
end

local function mentions_telegram(s)
  return s:find("телеграм", 1, true) ~= nil
    or s:find("телегу", 1, true) ~= nil
    or s:find("тг", 1, true) ~= nil
end

local function clean_prompt(s)
  s = trim(s or "")
  local changed = true
  while changed do
    changed = false
    for _, word in ipairs({ "пожалуйста", "плиз", "мне" }) do
      if s == word then
        s = ""
        changed = true
        break
      end
      local prefix = word .. " "
      if s:sub(1, #prefix) == prefix then
        s = trim(s:sub(#prefix + 1))
        changed = true
        break
      end
    end
    for _, suffix in ipairs({ " пожалуйста", " плиз" }) do
      if #s >= #suffix and s:sub(-#suffix) == suffix then
        s = trim(s:sub(1, #s - #suffix))
        changed = true
        break
      end
    end
  end

  local tail_changed = true
  while tail_changed do
    tail_changed = false
    for _, tail in ipairs(TELEGRAM_TAILS) do
      if #s > #tail and s:sub(-#tail) == tail then
        s = trim(s:sub(1, #s - #tail))
        tail_changed = true
      end
    end
    for _, verb in ipairs(DRAW_TAIL_VERBS) do
      local marker = " и " .. verb .. " "
      local idx = nil
      local search = 1
      while true do
        local i = s:find(marker, search, true)
        if not i then break end
        idx = i
        search = i + 1
      end
      if idx and idx > 1 then
        local rest = trim(s:sub(idx + #marker))
        if rest == "" or mentions_telegram(rest) then
          s = trim(s:sub(1, idx - 1))
          tail_changed = true
        end
      end
      local with_and = " и " .. verb
      if #s > #with_and and s:sub(-#with_and) == with_and then
        s = trim(s:sub(1, #s - #with_and))
        tail_changed = true
      elseif #s > #verb + 1 and s:sub(-#verb) == verb then
        local before = s:sub(1, #s - #verb)
        if before:sub(-1) == " " then
          s = trim(before)
          tail_changed = true
        end
      end
    end
  end
  return trim(s)
end

local function extract_after_prefix(norm, prefixes)
  for _, prefix in ipairs(prefixes) do
    if norm == prefix then
      return ""
    end
    if #norm > #prefix and norm:sub(1, #prefix + 1) == prefix .. " " then
      return trim(norm:sub(#prefix + 2))
    end
  end
  return nil
end

local function handle_command(raw_text)
  local norm = normalize(raw_text)
  if norm == "" then return nil end

  local draw_payload = extract_after_prefix(norm, DRAW_PREFIXES)
  if draw_payload ~= nil then
    local prompt = clean_prompt(draw_payload)
    if prompt == "" then
      return "Что именно нарисовать?"
    end
    local result = send_generated(prompt, nil)
    return result.text
  end

  local text_payload = extract_after_prefix(norm, TEXT_PREFIXES)
  if text_payload ~= nil then
    if trim(text_payload) == "" then
      return "Назови текст, который нужно отправить в Telegram."
    end
    local result = send_text(text_payload)
    return result.text
  end

  return nil
end

local plugin = {
  init = function()
    apply_settings(type(jarvis) == "table" and jarvis.settings or nil)
    update_status()
  end,

  configure = function(settings)
    if type(settings) ~= "table" then
      settings = type(jarvis) == "table" and jarvis.settings or nil
    end
    apply_settings(settings)
    update_status()
  end,

  command = function(text)
    local ok, reply = pcall(handle_command, text)
    if ok then return reply end
    set_status("Telegram: ошибка")
    return "Не удалось выполнить команду Telegram."
  end,

  tools = {
    {
      name = "send",
      description = "Отправляет текстовое сообщение в Telegram через настроенного бота.",
      parameters = {
        type = "object",
        properties = {
          text = { type = "string", description = "Текст сообщения (до 4096 символов)" },
        },
        required = { "text" },
      },
      handler = function(args)
        local ok, result = pcall(function()
          local text = type(args) == "table" and args.text or args
          return send_text(text)
        end)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить сообщение в Telegram." }
      end,
    },
    {
      name = "send_photo",
      description = "Отправляет картинку в Telegram по прямой HTTP или HTTPS-ссылке.",
      parameters = {
        type = "object",
        properties = {
          url = { type = "string", description = "Прямая ссылка на изображение" },
          caption = { type = "string", description = "Необязательная подпись (до 1024 символов)" },
        },
        required = { "url" },
      },
      handler = function(args)
        local ok, result = pcall(function()
          local url = type(args) == "table" and (args.url or args.photo) or args
          local caption = type(args) == "table" and args.caption or nil
          return send_photo_url(url, caption)
        end)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить картинку в Telegram." }
      end,
    },
    {
      name = "draw_and_send",
      description = "Генерирует картинку через Pollinations AI по текстовому описанию и отправляет её в Telegram.",
      parameters = {
        type = "object",
        properties = {
          prompt = { type = "string", description = "Что нарисовать, на русском или английском" },
          caption = { type = "string", description = "Необязательная подпись (до 1024 символов)" },
        },
        required = { "prompt" },
      },
      handler = function(args)
        local ok, result = pcall(function()
          local prompt = type(args) == "table" and args.prompt or args
          local caption = type(args) == "table" and args.caption or nil
          return send_generated(prompt, caption)
        end)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось нарисовать и отправить картинку." }
      end,
    },
  },
}

return plugin
