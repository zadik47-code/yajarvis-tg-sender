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
local MAX_DOCUMENT_BYTES = 900 * 1024
local DEFAULT_POLL_INTERVAL_S = 2
local MIN_POLL_INTERVAL_S = 1
local MAX_POLL_INTERVAL_S = 60
local MAX_VOICE_BYTES = 2 * 1024 * 1024
local MAX_SAY_CHARS = 600
local POLL_BACKOFF_BASE_MS = 2000
local POLL_BACKOFF_MAX_MS = 60000
local MODE_SAY = "say"
local MODE_CMD = "cmd"
local MODE_CMD_DURATION_MS = 120 * 1000
local MAX_MACRO_BUTTONS = 8
local MACRO_LIST_TIMEOUT_MS = 5000
local MACRO_RUN_TIMEOUT_MS = 30000
local DOH_TIMEOUT_MS = 25000

local TELEGRAM_API_ORIGIN = "https://api.telegram.org"
local TELEGRAM_BASE = TELEGRAM_API_ORIGIN .. "/bot"
local POLLINATIONS_BASE = "https://image.pollinations.ai/prompt/"

local cfg = {
  bot_token = "",
  chat_id = "",
  timeout_ms = DEFAULT_TIMEOUT_MS,
  image_size = DEFAULT_IMAGE_SIZE,
  listen_enabled = false,
  allowed_users = "",
  poll_interval_s = DEFAULT_POLL_INTERVAL_S,
}

local poll_timer = nil
local poll_gen = 0
local fail_streak = 0
local last_logged_err = nil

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

local function log_safe(text)
  if type(jarvis) == "table" and type(jarvis.log) == "function" then
    pcall(jarvis.log, tostring(text or ""))
  end
end

local function store_get(key)
  if type(jarvis) == "table" and type(jarvis.store) == "table"
      and type(jarvis.store.get) == "function" then
    local ok, value = pcall(jarvis.store.get, key)
    if ok then return value end
  end
  return nil
end

local function store_set(key, value)
  if type(jarvis) == "table" and type(jarvis.store) == "table"
      and type(jarvis.store.set) == "function" then
    local ok = pcall(jarvis.store.set, key, value)
    return ok == true
  end
  return false
end

local function timer_after(delay_ms, fn)
  if type(jarvis) ~= "table" or type(jarvis.timers) ~= "table"
      or type(jarvis.timers.after) ~= "function" then
    return nil
  end
  local ms = math.max(100, math.floor(tonumber(delay_ms) or 100))
  local ok, tid = pcall(jarvis.timers.after, ms, fn)
  if ok and tid ~= nil then return tid end
  return nil
end

local function timer_cancel(tid)
  if tid ~= nil and type(jarvis) == "table" and type(jarvis.timers) == "table"
      and type(jarvis.timers.cancel) == "function" then
    pcall(jarvis.timers.cancel, tid)
  end
end

local function now_ms()
  if type(jarvis) == "table" and type(jarvis.now) == "function" then
    local ok, value = pcall(jarvis.now)
    if ok and type(value) == "number" then return value end
  end
  return nil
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

local function truncate_bytes(s, max_bytes)
  s = tostring(s or "")
  local limit = math.max(0, math.floor(tonumber(max_bytes) or 0))
  if #s <= limit then return s end
  local cut = limit
  while cut > 0 do
    local next_byte = s:byte(cut + 1)
    if next_byte == nil or next_byte < 128 or next_byte >= 192 then break end
    cut = cut - 1
  end
  return s:sub(1, cut)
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

  if settings.listen_enabled ~= nil then
    cfg.listen_enabled = settings.listen_enabled == true
      or settings.listen_enabled == 1
      or settings.listen_enabled == "1"
      or settings.listen_enabled == "true"
  end

  if settings.allowed_users ~= nil then
    cfg.allowed_users = trim(tostring(settings.allowed_users))
  end

  if settings.poll_interval_s ~= nil then
    local n = tonumber(settings.poll_interval_s)
    if n and n == n and n >= MIN_POLL_INTERVAL_S and n <= MAX_POLL_INTERVAL_S then
      cfg.poll_interval_s = math.floor(n)
    else
      cfg.poll_interval_s = DEFAULT_POLL_INTERVAL_S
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
  if not ok then
    set_status("Telegram: укажите токен и chat_id")
  elseif cfg.listen_enabled then
    set_status("Telegram: слушаю")
  else
    set_status("Telegram: готов")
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
        .. "Подключения → VPN → «Через VPN» → «Плагины» или «Telegram и генерация картинок».", { transport = true }
    end
    return nil, "Не удалось связаться с Telegram API. Проверьте интернет и VPN для плагинов: "
      .. reason, { transport = true }
  end
  if type(res) ~= "table" then
    return nil, "Некорректный ответ Telegram.", {}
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
    return data or { ok = true }, nil, nil
  end
  local retry_after = data and type(data.parameters) == "table"
    and tonumber(data.parameters.retry_after) or nil
  local error_code = data and tonumber(data.error_code) or status
  return nil, telegram_error(status, data), {
    status = status,
    error_code = error_code,
    retry_after = retry_after,
  }
end

local function telegram_json(method, payload, token, timeout_ms)
  local bot_token = token or cfg.bot_token
  local url = TELEGRAM_BASE .. bot_token .. "/" .. method
  local ok_enc, body = pcall(jarvis.json.encode, payload or {})
  if not ok_enc then
    return nil, "Не удалось подготовить запрос к Telegram.", {}
  end
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    headers = { ["Content-Type"] = "application/json" },
    body = body,
    timeout_ms = timeout_ms or cfg.timeout_ms,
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

local function telegram_get(method, query, token, timeout_ms)
  local bot_token = token or cfg.bot_token
  local url = TELEGRAM_BASE .. bot_token .. "/" .. method
  if type(query) == "string" and query ~= "" then
    url = url .. "?" .. query
  end
  local ok, res = pcall(jarvis.fetch, url, {
    method = "GET",
    timeout_ms = timeout_ms or cfg.timeout_ms,
  })
  return parse_telegram_response(ok, res)
end

local function send_text_to(token, chat_id, raw, reply_markup)
  local text = trim(tostring(raw or ""))
  if text == "" or chat_id == nil or tostring(chat_id) == "" then
    return false, "пустой текст или чат"
  end
  text = utf8_truncate(text, MAX_TEXT_LEN)
  local payload = {
    chat_id = tostring(chat_id),
    text = text,
  }
  if type(reply_markup) == "table" then
    payload.reply_markup = reply_markup
  end
  local data, err = telegram_json("sendMessage", payload, token, math.min(cfg.timeout_ms, 10000))
  if not data then return false, err end
  return true, nil
end

local function answer_callback_query(token, callback_query_id, text, show_alert)
  if callback_query_id == nil or tostring(callback_query_id) == "" then
    return false, "нет callback_query_id"
  end
  local payload = { callback_query_id = tostring(callback_query_id) }
  local t = trim(tostring(text or ""))
  if t ~= "" then
    payload.text = utf8_truncate(t, 200)
    if show_alert == true then payload.show_alert = true end
  end
  local data, err = telegram_json("answerCallbackQuery", payload, token, math.min(cfg.timeout_ms, 10000))
  if not data then return false, err end
  return true, nil
end

local function edit_message_text(token, chat_id, message_id, raw, reply_markup)
  local text = trim(tostring(raw or ""))
  if text == "" or message_id == nil then
    return false, "пустое сообщение"
  end
  local payload = {
    chat_id = tostring(chat_id),
    message_id = message_id,
    text = utf8_truncate(text, MAX_TEXT_LEN),
  }
  if type(reply_markup) == "table" then
    payload.reply_markup = reply_markup
  end
  local data, err = telegram_json("editMessageText", payload, token, math.min(cfg.timeout_ms, 10000))
  if not data then return false, err end
  return true, nil
end

local function delete_message(token, chat_id, message_id)
  if message_id == nil then return false, "нет message_id" end
  local data, err = telegram_json("deleteMessage", {
    chat_id = tostring(chat_id),
    message_id = message_id,
  }, token, math.min(cfg.timeout_ms, 10000))
  if not data then return false, err end
  return true, nil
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

local function guess_mime(filename)
  local ext = tostring(filename or ""):lower():match("%.([^%.]+)$")
  if ext == "html" or ext == "htm" then return "text/html; charset=utf-8" end
  if ext == "md" then return "text/markdown; charset=utf-8" end
  if ext == "json" then return "application/json; charset=utf-8" end
  if ext == "csv" then return "text/csv; charset=utf-8" end
  return "text/plain; charset=utf-8"
end

local function sanitize_filename(name)
  local clean = tostring(name or "document.txt"):gsub("[^%w%._%-]", "_")
  clean = clean:gsub("%.%.", "_")
  if clean == "" then clean = "document.txt" end
  local ext = clean:match("^.+%.([%w]+)$")
  if not ext then
    clean = clean .. ".txt"
    ext = "txt"
  end
  if #clean > 120 then
    local base = clean:sub(1, 120 - #ext - 1)
    clean = base .. "." .. ext
  end
  return clean, ext
end

local function send_document_to_tg(filename, content, caption)
  local ok_cfg, cfg_err = configured()
  if not ok_cfg then
    return { ok = false, error = "not_configured", text = cfg_err }
  end
  local body_content = tostring(content or "")
  if body_content == "" then
    return { ok = false, error = "empty_content", text = "Пустое содержимое документа." }
  end
  if #body_content > MAX_DOCUMENT_BYTES then
    return { ok = false, error = "too_large", text = "Документ больше 900 КБ." }
  end
  local safe_name, ext = sanitize_filename(filename)
  local mime = guess_mime(safe_name)
  local cap = caption ~= nil and trim(tostring(caption)) or ""
  cap = utf8_truncate(cap, MAX_CAPTION_LEN)
  local boundary = "----YaJarvisDoc" .. tostring(random_seed())

  local parts = {}
  local function add_field(k, v)
    parts[#parts + 1] = "--" .. boundary .. "\r\n"
    parts[#parts + 1] = 'Content-Disposition: form-data; name="' .. k .. '"\r\n\r\n'
    parts[#parts + 1] = tostring(v) .. "\r\n"
  end
  add_field("chat_id", cfg.chat_id)
  if cap ~= "" then add_field("caption", cap) end
  parts[#parts + 1] = "--" .. boundary .. "\r\n"
  parts[#parts + 1] = 'Content-Disposition: form-data; name="document"; filename="'
    .. safe_name .. '"\r\n'
  parts[#parts + 1] = "Content-Type: " .. mime .. "\r\n\r\n"
  parts[#parts + 1] = body_content .. "\r\n"
  parts[#parts + 1] = "--" .. boundary .. "--\r\n"
  local body = table.concat(parts)
  local url = TELEGRAM_BASE .. cfg.bot_token .. "/sendDocument"
  local ok, res = pcall(jarvis.fetch, url, {
    method = "POST",
    headers = { ["Content-Type"] = "multipart/form-data; boundary=" .. boundary },
    body = body,
    timeout_ms = cfg.timeout_ms,
  })
  local data, terr = parse_telegram_response(ok, res)
  if not data then
    set_status("Telegram: ошибка")
    return { ok = false, error = "telegram_error", text = terr, filename = safe_name }
  end
  set_status("Telegram: документ отправлен")
  return {
    ok = true,
    text = "Файл " .. safe_name .. " отправлен в Telegram.",
    filename = safe_name,
    mime = mime,
    message_id = message_id_from(data),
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

local send_now_playing

local function is_now_playing_query(norm)
  if norm == "" then return false end
  if norm:find("шазам", 1, true) ~= nil then return true end
  if not mentions_telegram(norm) then return false end
  for _, phrase in ipairs({
    "что играет", "что сейчас играет", "что за песня", "что за трек",
    "какая песня", "какой трек", "какая музыка", "кто поет", "кто поёт",
    "название трека", "название песни", "исполнител", "текущий трек",
    "текущая песня", "что слушает",
  }) do
    if norm:find(phrase, 1, true) ~= nil then return true end
  end
  return false
end

local function handle_command(raw_text)
  local norm = normalize(raw_text)
  if norm == "" then return nil end

  if is_now_playing_query(norm) then
    local result = send_now_playing()
    return result.text
  end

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

local function parse_allowed()
  local map = {}
  local raw = tostring(cfg.allowed_users or "")
  for id in raw:gmatch("%-?%d+") do
    map[id] = true
  end
  if next(map) == nil and cfg.chat_id ~= "" then
    local chat_id = cfg.chat_id:match("^%-?%d+$")
    if chat_id then map[chat_id] = true end
  end
  return map
end

local function speak_text(text)
  local spoken = trim(tostring(text or ""))
  if spoken == "" then return false, "пустой текст" end
  spoken = utf8_truncate(spoken, MAX_SAY_CHARS)
  if type(jarvis) ~= "table" or type(jarvis.say) ~= "function" then
    return false, "jarvis.say недоступен"
  end
  local ok, err = pcall(jarvis.say, spoken)
  if not ok then
    return false, err
  end
  return true, nil, spoken
end

local function ask_jarvis(text, speak)
  if type(jarvis) ~= "table" or type(jarvis.ask) ~= "function" then
    return nil, "jarvis.ask недоступен (нужно ядро YaJarvis 0.11.x с правом ask)"
  end
  local ok, res = pcall(jarvis.ask, tostring(text or ""), { speak = speak == true })
  if not ok then
    return nil, clean_error(res)
  end
  if type(res) ~= "table" then
    return nil, "некорректный ответ ассистента"
  end
  if res.ok ~= true then
    return nil, clean_error(res.error or "ассистент не ответил")
  end
  local answer = trim(tostring(res.answer or ""))
  if answer == "" then
    return nil, "ассистент вернул пустой ответ"
  end
  return answer, nil
end

send_now_playing = function()
  local answer, err = ask_jarvis("что сейчас играет", false)
  if not answer then
    return {
      ok = false,
      error = "ask_failed",
      text = "Не_Shazam: не удалось узнать, что играет: " .. tostring(err),
    }
  end
  local message = "🎵 Не_Shazam\n" .. utf8_truncate(answer, 3800)
  local res = send_text(message)
  if not res.ok then
    return res
  end
  return {
    ok = true,
    text = "Отправил в Telegram: " .. utf8_truncate(answer, 350),
    message_id = res.message_id,
    now_playing = answer,
  }
end

local function call_plugin_tool(plugin_id, tool_name, args, timeout_ms)
  if type(jarvis) ~= "table" or type(jarvis.plugins) ~= "table"
      or type(jarvis.plugins.call) ~= "function" then
    return nil, "jarvis.plugins.call недоступен (нужно право plugins и ядро 0.11.2+)"
  end
  local opts = {}
  if type(timeout_ms) == "number" and timeout_ms >= 1000 then
    opts.timeout_ms = math.floor(timeout_ms)
  end
  local ok, reply = pcall(jarvis.plugins.call, plugin_id, tool_name, args or {}, opts)
  if not ok then
    return nil, clean_error(reply)
  end
  if type(reply) ~= "table" then
    return nil, "некорректный ответ плагина"
  end
  if reply.ok ~= true then
    local code = reply.code and (" [" .. tostring(reply.code) .. "]") or ""
    return nil, clean_error(reply.error or "плагин не ответил") .. code
  end
  if type(reply.result) == "table" and reply.result.ok == false then
    return nil, clean_error(reply.result.text or reply.result.error or "плагин вернул ошибку")
  end
  return reply.result, nil
end

local function current_mode_mode()
  local now = now_ms()
  local mode = trim(tostring(store_get("mode") or ""))
  if mode ~= MODE_CMD and mode ~= MODE_SAY then
    if store_get("mode") ~= nil then
      store_set("mode", nil)
      store_set("mode_until", nil)
    end
    return MODE_SAY
  end
  if mode == MODE_CMD then
    local until_ms = tonumber(store_get("mode_until"))
    if now == nil or until_ms == nil or until_ms <= now then
      store_set("mode", nil)
      store_set("mode_until", nil)
      return MODE_SAY
    end
  end
  return mode
end

local function set_mode(mode)
  if mode == MODE_CMD then
    local now = now_ms() or 0
    store_set("mode", MODE_CMD)
    store_set("mode_until", now + MODE_CMD_DURATION_MS)
    return MODE_CMD, now + MODE_CMD_DURATION_MS
  end
  store_set("mode", nil)
  store_set("mode_until", nil)
  return MODE_SAY, nil
end

local function mode_summary()
  local mode = current_mode_mode()
  if mode == MODE_CMD then
    local until_ms = tonumber(store_get("mode_until"))
    local now = now_ms()
    local left = 0
    if until_ms and now then left = math.max(0, math.ceil((until_ms - now) / 1000)) end
    return "команда (ещё ~" .. tostring(left) .. " с)"
  end
  return "озвучка"
end

local function macro_items_from(result)
  local items = nil
  if type(result) == "table" then
    if type(result.macro_list) == "table" then
      items = result.macro_list
    elseif type(result.macros) == "table" then
      items = result.macros
    end
  end
  local out = {}
  if type(items) ~= "table" then return out end
  for _, m in ipairs(items) do
    if type(m) == "table" then
      local id = trim(tostring(m.id or m.name or ""))
      local name = trim(tostring(m.name or m.id or ""))
      if id ~= "" and name ~= "" then
        out[#out + 1] = {
          id = id,
          name = name,
          enabled = m.enabled ~= false,
          builtin = m.builtin == true,
        }
      end
    end
  end
  return out
end

local function fetch_macro_list()
  local res, err = call_plugin_tool("voice-macros", "macro_list", {}, MACRO_LIST_TIMEOUT_MS)
  if not res then
    log_safe("не удалось получить макросы voice-macros: " .. tostring(err))
    return {}
  end
  return macro_items_from(res)
end

local function actions_menu_text()
  local mode = current_mode_mode()
  local lines = { "Управление колонкой YaJarvis", "Режим: " .. mode_summary() }
  if mode == MODE_CMD then
    lines[#lines + 1] = "Следующее текстовое или голосовое сообщение выполнится как команда."
  else
    lines[#lines + 1] = "Обычные сообщения озвучиваются на колонке."
  end
  lines[#lines + 1] = "Кнопка «Режим команды» включает его на 2 минуты."
  return table.concat(lines, "\n")
end

local function actions_menu_markup()
  local macros = fetch_macro_list()
  local rows = {
    {
      { text = "Проверить пинг", callback_data = "run:ping" },
      { text = "Проверить DoH", callback_data = "run:doh" },
    },
    {
      { text = "🎵 Не_Shazam — что играет", callback_data = "run:now" },
    },
    {
      { text = "Режим команды (2 мин)", callback_data = "mode:cmd" },
      { text = "Режим озвучки", callback_data = "mode:say" },
    },
  }
  for _, m in ipairs(macros) do
    if #rows >= MAX_MACRO_BUTTONS + 2 then break end
    if m.enabled then
      local label = m.name
      if utf8_len(label) > 28 then label = utf8_truncate(label, 27) .. "…" end
      rows[#rows + 1] = {
        { text = label, callback_data = "macro:" .. truncate_bytes(m.id, 58) },
      }
    end
  end
  rows[#rows + 1] = {
    { text = "Закрыть", callback_data = "action:close" },
  }
  return { inline_keyboard = rows }
end

local function run_assistant_command(text, token, chat_id, source_label)
  local prompt = trim(tostring(text or ""))
  if prompt == "" then
    send_text_to(token, chat_id, "Пустая команда.")
    return
  end
  local answer, err = ask_jarvis(prompt, false)
  if not answer then
    send_text_to(token, chat_id,
      (source_label or "Команда") .. ": не удалось выполнить.\n" .. tostring(err))
    return
  end
  local ok_say, say_err, spoken = speak_text(answer)
  if ok_say then
    send_text_to(token, chat_id,
      "✅ " .. (source_label or "Команда") .. " выполнена.\n"
      .. utf8_truncate(spoken or answer, 3600))
  else
    send_text_to(token, chat_id,
      "✅ " .. (source_label or "Команда") .. " выполнена, но не удалось озвучить: "
      .. clean_error(say_err) .. "\n" .. utf8_truncate(answer, 3500))
  end
end

local function run_doh_check(token, chat_id)
  local res, err = call_plugin_tool("doh-checker", "dns_check_ai", {}, DOH_TIMEOUT_MS)
  if not res then
    send_text_to(token, chat_id, "Не удалось проверить DoH: " .. tostring(err))
    return
  end
  local lines = { "Проверка DoH под ИИ-агентов" }
  local results = type(res.results) == "table" and res.results or {}
  for _, r in ipairs(results) do
    if type(r) == "table" and r.ok then
      local mark = (r.host == res.active) and "[активен] " or (r.all_ok and "[OK] " or "[частично] ")
      local suffix = r.partial and (", пропущено " .. tostring(r.skipped_domains or 0)) or ""
      lines[#lines + 1] = mark .. tostring(r.host) .. " — " .. tostring(r.ok_count or 0)
        .. "/" .. tostring(r.total_domains or 0) .. ", ~" .. tostring(r.ms or 0) .. " мс" .. suffix
    elseif type(r) == "table" then
      lines[#lines + 1] = "[FAIL] " .. tostring(r.host) .. " — " .. tostring(r.error or "ошибка")
    end
  end
  if res.best then
    lines[#lines + 1] = "Лучший под ИИ: " .. tostring(res.best)
  else
    lines[#lines + 1] = "Рабочих DoH-серверов не найдено."
  end
  lines[#lines + 1] = "Активный в плагине: " .. tostring(res.active or "неизвестно")
  local report = table.concat(lines, "\n")
  local ok_say, say_err = speak_text("Проверка DoH. Лучший сервер: "
    .. (res.best and tostring(res.best) or "не найден."))
  send_text_to(token, chat_id, report .. (ok_say and "" or ("\n\nНе удалось озвучить: " .. clean_error(say_err))))
end

local function run_macro_callback(macro_id, token, chat_id)
  local id = trim(tostring(macro_id or ""))
  if id == "" then
    send_text_to(token, chat_id, "Не указан макрос.")
    return
  end
  local res, err = call_plugin_tool("voice-macros", "macro_run", { name = id, id = id }, MACRO_RUN_TIMEOUT_MS)
  if not res then
    send_text_to(token, chat_id, "Не удалось выполнить макрос «" .. id .. "»: " .. tostring(err))
    return
  end
  local speech = type(res) == "table" and trim(tostring(res.speech or "")) or ""
  local text = type(res) == "table" and trim(tostring(res.text or "")) or ""
  -- voice-macros: macro_run сам озвучивает speech через jarvis.say; если
  -- speech пустой, плагин мог ничего не сказать — тогда озвучим итог здесь.
  if speech == "" and text ~= "" then
    speak_text(text)
  end
  local label = type(res) == "table" and tostring(res.macro or id) or id
  send_text_to(token, chat_id,
    "▶ Макрос «" .. label .. "» выполнен."
    .. (speech ~= "" and ("\n" .. utf8_truncate(speech, 3500)) or ""))
end

local function command_text_arg(text)
  local rest = trim(tostring(text or ""):gsub("^%S+", "", 1))
  return rest
end

local function process_callback_query(token, cq)
  if type(cq) ~= "table" then return end
  if type(cq.from) == "table" and cq.from.is_bot == true then return end
  local data = trim(tostring(cq.data or ""))
  local from_id = (type(cq.from) == "table" and cq.from.id ~= nil)
    and tostring(cq.from.id) or ""
  local message = type(cq.message) == "table" and cq.message or {}
  local chat_id = (type(message.chat) == "table" and message.chat.id ~= nil)
    and tostring(message.chat.id) or from_id
  local message_id = message.message_id
  local cq_id = cq.id

  local allow = parse_allowed()
  if next(allow) == nil then
    answer_callback_query(token, cq_id, "Доступ не настроен", true)
    if chat_id ~= "" then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id .. "\nID чата: " .. chat_id
        .. "\nДоступ не настроен: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram и генерация картинок».")
    end
    return
  end
  if allow[from_id] ~= true and allow[chat_id] ~= true then
    answer_callback_query(token, cq_id, "Доступ не разрешён", true)
    log_safe("callback от неразрешённого ID " .. from_id .. " проигнорирован")
    return
  end

  if data == "run:ping" then
    answer_callback_query(token, cq_id, "Проверяю пинг…")
    run_assistant_command("проверь пинг", token, chat_id, "Проверка пинга")
  elseif data == "run:doh" then
    answer_callback_query(token, cq_id, "Проверяю DoH…")
    run_doh_check(token, chat_id)
  elseif data == "run:now" then
    answer_callback_query(token, cq_id, "Узнаю, что играет…")
    local res = send_now_playing()
    if not res.ok then
      send_text_to(token, chat_id, tostring(res.text or "Не_Shazam: не удалось узнать, что играет."))
    end
  elseif data == "mode:cmd" then
    set_mode(MODE_CMD)
    answer_callback_query(token, cq_id, "Режим команды на 2 минуты")
    if message_id ~= nil then
      edit_message_text(token, chat_id, message_id, actions_menu_text(), actions_menu_markup())
    else
      send_text_to(token, chat_id, actions_menu_text(), actions_menu_markup())
    end
  elseif data == "mode:say" then
    set_mode(MODE_SAY)
    answer_callback_query(token, cq_id, "Режим озвучки")
    if message_id ~= nil then
      edit_message_text(token, chat_id, message_id, actions_menu_text(), actions_menu_markup())
    else
      send_text_to(token, chat_id, actions_menu_text(), actions_menu_markup())
    end
  elseif data == "action:close" then
    answer_callback_query(token, cq_id, "Закрыто")
    if message_id ~= nil then
      delete_message(token, chat_id, message_id)
    end
  elseif data:sub(1, 6) == "macro:" then
    local macro_id = trim(data:sub(7))
    answer_callback_query(token, cq_id, "Запускаю макрос…")
    run_macro_callback(macro_id, token, chat_id)
  else
    answer_callback_query(token, cq_id, "Неизвестное действие")
  end
end

local function guess_audio_format(file_path)
  local path = tostring(file_path or "")
  local ext = path:match("%.([A-Za-z0-9]+)$")
  if not ext then return "ogg" end
  local low = ext:lower()
  if low == "oga" or low == "ogg" or low == "opus" then return "ogg" end
  if low == "wav" or low == "mp3" or low == "m4a" or low == "webm" then return low end
  return "ogg"
end

local function transcribe_media(token, media)
  if type(media) ~= "table" or type(media.file_id) ~= "string" or media.file_id == "" then
    return nil, "Голосовое сообщение не найдено."
  end
  local size = tonumber(media.file_size or 0) or 0
  if size > MAX_VOICE_BYTES then
    return nil, "Голосовое слишком большое: максимум 2 МБ."
  end
  local info, gerr = telegram_get("getFile", "file_id=" .. url_encode(media.file_id), token, 10000)
  if not info or type(info.result) ~= "table" then
    return nil, "Не удалось получить файл голосового: " .. tostring(gerr or "пустой ответ")
  end
  local file_info = info.result
  local file_path = file_info.file_path
  if type(file_path) ~= "string" or file_path == "" or file_path:find("%.%.") or file_path:find("%s") then
    return nil, "Telegram вернул некорректный путь к голосовому файлу."
  end
  local dl_url = TELEGRAM_API_ORIGIN .. "/file/bot" .. token .. "/" .. file_path
  local ok_dl, res = pcall(jarvis.fetch, dl_url, {
    method = "GET",
    response_encoding = "base64",
    timeout_ms = 20000,
  })
  if not ok_dl then
    return nil, "Не удалось скачать голосовое: " .. describe_network_error(res)
  end
  if type(res) ~= "table" then
    return nil, "Некорректный ответ при скачивании голосового."
  end
  local status = tonumber(res.status) or 0
  local b64 = res.body_base64
  if res.ok ~= true or status ~= 200 or type(b64) ~= "string" or b64 == "" then
    return nil, "Не удалось скачать голосовое (HTTP " .. tostring(status) .. ")."
  end
  if #b64 > 3 * 1024 * 1024 then
    return nil, "Голосовое слишком большое: максимум 2 МБ."
  end
  if type(jarvis) ~= "table" or type(jarvis.transcribe) ~= "function" then
    return nil, "Распознавание речи недоступно: выберите STT-провайдера в настройках YaJarvis."
  end
  local fmt = guess_audio_format(file_path or media.mime_type)
  local ok_tr, tr = pcall(jarvis.transcribe, b64, { format = fmt })
  if not ok_tr then
    return nil, "Не удалось распознать голосовое: " .. clean_error(tr)
  end
  if type(tr) ~= "table" or not tr.ok then
    return nil, "Не удалось распознать голосовое: "
      .. clean_error(type(tr) == "table" and tr.error or "ошибка распознавания")
  end
  local heard = trim(tr.text)
  if heard == "" then
    return nil, "Не удалось разобрать слова в голосовом сообщении."
  end
  return heard, nil
end

local function process_message(token, msg)
  if type(msg) ~= "table" or type(msg.chat) ~= "table" or msg.chat.id == nil then
    return
  end
  if type(msg.from) == "table" and msg.from.is_bot == true then
    return
  end
  local chat_id = tostring(msg.chat.id)
  local from_id = (type(msg.from) == "table" and msg.from.id ~= nil)
    and tostring(msg.from.id) or chat_id
  local text = trim(type(msg.text) == "string" and msg.text or "")
  local cmd = nil
  local first = text:match("^(%S+)")
  if first and first:sub(1, 1) == "/" then
    cmd = first:gsub("@[%w_]+$", ""):lower()
  end

  local allow = parse_allowed()
  if next(allow) == nil then
    if cmd ~= nil or text ~= "" or msg.voice ~= nil or msg.audio ~= nil then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id
        .. "\nID чата: " .. chat_id
        .. "\nДоступ не настроен: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram и генерация картинок».")
    end
    return
  end
  if allow[from_id] ~= true and allow[chat_id] ~= true then
    if cmd == "/start" or cmd == "/help" or cmd == "/whoami" then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id .. "\nID чата: " .. chat_id
        .. "\nДоступ не разрешён: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram и генерация картинок».")
    else
      log_safe("сообщение от неразрешённого ID " .. from_id .. " проигнорировано")
    end
    return
  end

  if cmd ~= nil then
    if cmd == "/start" or cmd == "/help" then
      send_text_to(token, chat_id,
        "Telegram → колонка активна.\n"
        .. "Обычный текст или голосовое сообщение — озвучивается на колонке.\n"
        .. "В режиме команды (2 мин) следующее сообщение выполняется как команда для ассистента.\n"
        .. "Команды: /actions — меню кнопок, /ping — проверить пинг, /doh — проверить DoH, "
        .. "/now — «Не_Shazam»: отправить, что играет, /cmd [текст] — режим команды или выполнить команду сразу, "
        .. "/say — режим озвучки, /status — состояние, /whoami — ваш ID.")
      return
    end
    if cmd == "/whoami" then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id .. "\nID чата: " .. chat_id)
      return
    end
    if cmd == "/actions" then
      send_text_to(token, chat_id, actions_menu_text(), actions_menu_markup())
      return
    end
    if cmd == "/say" then
      set_mode(MODE_SAY)
      send_text_to(token, chat_id, "🔊 Режим озвучки включён. Обычные сообщения озвучиваются на колонке.")
      return
    end
    if cmd == "/cmd" then
      local arg = command_text_arg(text)
      if arg == "" then
        set_mode(MODE_CMD)
        send_text_to(token, chat_id,
          "🛠 Режим команды включён на 2 минуты.\nОтправьте следующее текстовое или голосовое сообщение — оно выполнится как команда для ассистента, затем режим сбросится на озвучку.")
        return
      end
      set_mode(MODE_SAY)
      run_assistant_command(arg, token, chat_id, "Команда")
      return
    end
    if cmd == "/ping" then
      run_assistant_command("проверь пинг", token, chat_id, "Проверка пинга")
      return
    end
    if cmd == "/doh" then
      run_doh_check(token, chat_id)
      return
    end
    if cmd == "/now" or cmd == "/shazam" then
      local res = send_now_playing()
      if not res.ok then
        send_text_to(token, chat_id, tostring(res.text or "Не_Shazam: не удалось узнать, что играет."))
      end
      return
    end
    if cmd == "/status" then
      local allowed = parse_allowed()
      local ids = {}
      for id in pairs(allowed) do ids[#ids + 1] = id end
      table.sort(ids)
      send_text_to(token, chat_id,
        "Прослушивание: " .. (cfg.listen_enabled and "включено" or "выключено")
        .. "\nРежим: " .. mode_summary()
        .. "\nИнтервал опроса: " .. tostring(cfg.poll_interval_s) .. " с"
        .. "\nРазрешённые ID: " .. (#ids > 0 and table.concat(ids, ", ") or "нет")
        .. "\nОзвучка на колонке: " .. (type(jarvis) == "table" and type(jarvis.say) == "function" and "доступна" or "недоступна"))
      return
    end
    send_text_to(token, chat_id,
      "Неизвестная команда. Есть /actions, /ping, /doh, /now, /cmd, /say, /status, /help, /whoami. "
      .. "Обычный текст или голосовое сообщение озвучивается на колонке.")
    return
  end

  local mode = current_mode_mode()
  if msg.voice ~= nil or msg.audio ~= nil then
    local media = msg.voice or msg.audio
    local heard, err = transcribe_media(token, media)
    if not heard then
      send_text_to(token, chat_id, err or "Не удалось распознать голосовое сообщение.")
      return
    end
    local caption = trim(type(msg.caption) == "string" and msg.caption or "")
    if caption ~= "" then
      heard = caption .. ": " .. heard
    end
    if mode == MODE_CMD then
      set_mode(MODE_SAY)
      run_assistant_command(heard, token, chat_id, "Команда из голосового")
      return
    end
    local ok_say, say_err, spoken = speak_text(heard)
    if ok_say then
      send_text_to(token, chat_id,
        "🎙 «" .. utf8_truncate(spoken or heard, 3500) .. "»\n\nОзвучил на колонке.")
    else
      send_text_to(token, chat_id,
        "🎙 «" .. utf8_truncate(heard, 3500) .. "»\n\nНе удалось озвучить на колонке: "
        .. clean_error(say_err))
    end
    return
  end

  if text ~= "" then
    if mode == MODE_CMD then
      set_mode(MODE_SAY)
      run_assistant_command(text, token, chat_id, "Команда")
      return
    end
    local ok_say, say_err, spoken = speak_text(text)
    if ok_say then
      send_text_to(token, chat_id,
        "🔊 Озвучил на колонке:\n" .. utf8_truncate(spoken or text, 3600))
    else
      send_text_to(token, chat_id,
        "Не удалось озвучить на колонке: " .. clean_error(say_err))
    end
  end
end

local schedule_poll

local function poll_once(my_gen)
  if my_gen ~= poll_gen then return end
  if not cfg.listen_enabled then return end
  local token = cfg.bot_token
  if token == "" then return end
  if type(jarvis) ~= "table" or type(jarvis.fetch) ~= "function" then return end

  local stored_offset = tonumber(store_get("offset"))
  local first_run = stored_offset == nil
  local next_offset = stored_offset
  local query = "limit=10&timeout=0"
  if stored_offset ~= nil and stored_offset >= 0 then
    query = query .. "&offset=" .. tostring(math.floor(stored_offset))
  end
  local data, err, meta = telegram_get("getUpdates", query, token, cfg.timeout_ms)
  if my_gen ~= poll_gen then return end

  local updates = nil
  if data then
    if type(data.result) == "table" then updates = data.result else updates = {} end
  end

  if not updates then
    fail_streak = fail_streak + 1
    local err_s = clean_error(err)
    local retry_after = meta and tonumber(meta.retry_after) or nil
    local backoff = POLL_BACKOFF_BASE_MS * (2 ^ math.min(6, fail_streak - 1))
    if retry_after and retry_after > 0 then
      backoff = math.max(backoff, math.min(retry_after * 1000, POLL_BACKOFF_MAX_MS))
    end
    backoff = math.min(POLL_BACKOFF_MAX_MS, math.max(1000, math.floor(backoff)))
    if err_s ~= last_logged_err or fail_streak == 1 or fail_streak % 5 == 0 then
      log_safe("ошибка getUpdates: " .. err_s)
      last_logged_err = err_s
    end
    local code = meta and tonumber(meta.error_code or meta.status) or nil
    local low = err_s:lower()
    if code == 401 or low:find("неверный токен", 1, true) then
      set_status("Telegram: неверный токен")
    elseif code == 409 or low:find("conflict", 1, true)
        or low:find("terminated by other", 1, true) then
      set_status("Telegram: конфликт 409 — бот уже запущен в другом месте")
    elseif code == 429 or (retry_after and retry_after > 0) then
      set_status("Telegram: лимит запросов, пауза")
    else
      set_status("Telegram: нет связи — проверьте VPN для плагинов")
    end
    if not schedule_poll(backoff, my_gen) then
      set_status("Telegram: нужны таймеры для прослушивания")
    end
    return
  end

  if fail_streak > 0 then
    log_safe("связь с Telegram восстановлена")
  end
  fail_streak = 0
  last_logged_err = nil
  if cfg.listen_enabled then
    set_status("Telegram: слушаю")
  end

  local count = #updates
  local now = now_ms()
  local now_s = now and math.floor(now / 1000) or nil
  for i = 1, count do
    local upd = updates[i]
    if type(upd) == "table" and type(upd.update_id) == "number" then
      local update_id = math.floor(upd.update_id)
      local not_stale = stored_offset == nil or update_id >= stored_offset
      local newer = next_offset == nil or update_id >= next_offset
      if not_stale and newer then
        next_offset = update_id + 1
        store_set("offset", next_offset)
        local msg = upd.message
        local cq = upd.callback_query
        local stamp = nil
        if type(msg) == "table" and type(msg.date) == "number" then
          stamp = msg.date
        elseif type(cq) == "table" and type(cq.message) == "table"
            and type(cq.message.date) == "number" then
          stamp = cq.message.date
        end
        local too_old = first_run and count > 3 and i <= count - 3
          and stamp ~= nil and now_s ~= nil and (now_s - stamp > 300)
        if type(msg) == "table" and not too_old then
          local ok_p, perr = pcall(process_message, token, msg)
          if not ok_p then
            log_safe("ошибка обработки сообщения: " .. clean_error(perr))
          end
        elseif type(cq) == "table" and not too_old then
          local ok_c, cerr = pcall(process_callback_query, token, cq)
          if not ok_c then
            log_safe("ошибка обработки кнопки: " .. clean_error(cerr))
          end
        end
      end
    end
  end

  local delay_ms = count > 0 and 150 or (cfg.poll_interval_s * 1000)
  if not schedule_poll(delay_ms, my_gen) then
    set_status("Telegram: нужны таймеры для прослушивания")
  end
end

schedule_poll = function(delay_ms, my_gen)
  if poll_timer ~= nil then
    timer_cancel(poll_timer)
    poll_timer = nil
  end
  if my_gen ~= poll_gen then return false end
  local function tick()
    poll_timer = nil
    if my_gen ~= poll_gen then return end
    local ok, err = pcall(poll_once, my_gen)
    if not ok then
      log_safe("ошибка опроса Telegram: " .. clean_error(err))
      if my_gen == poll_gen and cfg.listen_enabled then
        fail_streak = fail_streak + 1
        local backoff = math.min(
          POLL_BACKOFF_MAX_MS,
          POLL_BACKOFF_BASE_MS * (2 ^ math.min(6, fail_streak - 1))
        )
        schedule_poll(backoff, my_gen)
      end
    end
  end
  local tid = timer_after(delay_ms, tick)
  if tid == nil then
    log_safe("не удалось запланировать опрос Telegram")
    return false
  end
  poll_timer = tid
  return true
end

local function restart_polling()
  poll_gen = poll_gen + 1
  fail_streak = 0
  last_logged_err = nil
  if poll_timer ~= nil then
    timer_cancel(poll_timer)
    poll_timer = nil
  end
  if cfg.listen_enabled and cfg.bot_token ~= "" then
    set_status("Telegram: слушаю")
    if not schedule_poll(150, poll_gen) then
      set_status("Telegram: нужны таймеры для прослушивания")
    end
  else
    update_status()
  end
end

local plugin = {
  init = function()
    apply_settings(type(jarvis) == "table" and jarvis.settings or nil)
    restart_polling()
  end,

  configure = function(settings)
    if type(settings) ~= "table" then
      settings = type(jarvis) == "table" and jarvis.settings or nil
    end
    apply_settings(settings)
    restart_polling()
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
      name = "now_playing",
      description = "«Не_Shazam»: спрашивает у колонки, какой трек сейчас играет, и отправляет название трека и исполнителя в Telegram.",
      parameters = {
        type = "object",
        properties = {},
      },
      handler = function()
        local ok, result = pcall(send_now_playing)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не_Shazam: не удалось отправить трек в Telegram." }
      end,
    },
    {
      name = "send_document",
      description = "Создать текстовый, Markdown или HTML-документ (рассказ, инструкцию, конспект, список) и отправить его файлом в Telegram.",
      parameters = {
        type = "object",
        properties = {
          filename = {
            type = "string",
            description = "Имя файла с расширением, например: story.html, guide.md, note.txt",
          },
          content = {
            type = "string",
            description = "Полный текст или HTML-код документа",
          },
          caption = {
            type = "string",
            description = "Короткая подпись к файлу в Telegram (необязательно)",
          },
        },
        required = { "filename", "content" },
      },
      handler = function(args)
        if type(args) ~= "table" then
          return { ok = false, error = "invalid_args", text = "Не переданы параметры документа." }
        end
        local ok, result = pcall(send_document_to_tg, args.filename, args.content, args.caption)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить документ в Telegram." }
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
