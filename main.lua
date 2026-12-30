-- Telegram-диспетчер YaJarvis 1.4.1 (Lua 5.4, api 1).
-- Команды колонки, текст, документы и прямой поиск через internet-search.

local DEFAULT_TIMEOUT_MS = 7000
local MIN_TIMEOUT_MS = 2000
local MAX_TIMEOUT_MS = 15000
local MAX_TEXT_LEN = 4096
local MAX_CAPTION_LEN = 1024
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

local BOT_COMMANDS = {
  { command = "panel", description = "Открыть умный пульт" },
  { command = "state", description = "Живой статус колонки" },
  { command = "find", description = "Одна ссылка с короткой выдержкой" },
  { command = "search", description = "До четырёх источников" },
  { command = "cmd", description = "Выполнить команду на колонке" },
  { command = "now", description = "Не_Shazam: что играет" },
  { command = "moment", description = "Сохранить музыкальный момент" },
  { command = "later", description = "Записи на потом" },
  { command = "show", description = "Полная сохранённая запись" },
  { command = "forget", description = "Удалить одну запись" },
  { command = "todo", description = "Список дел с кнопками" },
  { command = "radio", description = "Радиостанции, жанры и импорт" },
  { command = "volume", description = "Установить громкость колонки" },
  { command = "mute", description = "Временно отключить озвучку пульта" },
  { command = "health", description = "Состояние пульта" },
  { command = "status", description = "Статус бота" },
  { command = "say", description = "Режим озвучки" },
  { command = "actions", description = "Меню действий и макросов" },
  { command = "help", description = "Справка по командам" },
}

local cfg = {
  bot_token = "",
  chat_id = "",
  timeout_ms = DEFAULT_TIMEOUT_MS,
  listen_enabled = false,
  silent_notifications = false,
  allowed_users = "",
  poll_interval_s = DEFAULT_POLL_INTERVAL_S,
}

local poll_timer = nil
local poll_gen = 0
local fail_streak = 0
local last_logged_err = nil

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

-- Telegram ID приходят из JSON числами. В Lua 5.4 они могут оказаться
-- дробными (42.0), поэтому приводим целые ID к обычной строке "42":
-- иначе сравнение с allowed_users и chat_id не срабатывает.
local function id_text(value)
  if type(value) == "number" then
    local integer = math.tointeger(value)
    if integer then return tostring(integer) end
  end
  return tostring(value or "")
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

  if settings.silent_notifications ~= nil then
    cfg.silent_notifications = settings.silent_notifications == true or settings.silent_notifications == 1
      or settings.silent_notifications == "1" or settings.silent_notifications == "true"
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
    return "Telegram отклонил ссылку или содержимое запроса."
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
        .. "Подключения → VPN → «Через VPN» → «Плагины» или «Telegram-диспетчер YaJarvis».", { transport = true }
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
  local success = status >= 200 and status < 300 and data and data.ok == true
  if success then
    return data, nil, nil
  end
  if status >= 200 and status < 300 and (not data or type(data.ok) ~= "boolean") then
    return nil, "Некорректный ответ Telegram: ожидался JSON с полем ok.", { status = status }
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

local function sync_bot_menu()
  if not cfg.listen_enabled or cfg.bot_token == "" then return end
  if type(jarvis) ~= "table" or type(jarvis.fetch_async) ~= "function" then return end
  local function post(method, payload, failure)
    local ok_enc, body = pcall(jarvis.json.encode, payload)
    if not ok_enc then
      log_safe(failure .. ": не удалось подготовить запрос")
      return
    end
    local ok_call, request_id = pcall(jarvis.fetch_async, TELEGRAM_BASE .. cfg.bot_token .. "/" .. method, {
      method = "POST",
      headers = { ["Content-Type"] = "application/json" },
      body = body,
      timeout_ms = math.min(cfg.timeout_ms, 8000),
    }, function(res)
      if type(res) ~= "table" or res.ok ~= true then
        log_safe(failure)
      end
    end)
    if not ok_call or request_id == nil then
      log_safe(failure .. ": " .. clean_error(ok_call and "запрос не принят" or request_id))
    end
  end
  post("setMyCommands", { commands = BOT_COMMANDS }, "не удалось обновить меню бота")
  post("setChatMenuButton", { menu_button = { type = "commands" } }, "не удалось настроить кнопку меню бота")
end

local MAX_TOTAL_UNITS = 32768
local function telegram_chunks(raw)
  local text = tostring(raw or "")
  if not utf8.len(text) then return nil, "Текст содержит некорректный UTF-8." end
  local units, chunk_units, start = 0, 0, 1
  local chunks = {}
  for pos, cp in utf8.codes(text) do
    local width = cp > 65535 and 2 or 1
    units = units + width
    if units > MAX_TOTAL_UNITS then return nil, "Текст слишком длинный: максимум 32768 единиц UTF-16." end
    if chunk_units + width > MAX_TEXT_LEN then
      local piece = text:sub(start, pos - 1)
      -- Move a complete trailing line to the next message where possible.
      local last_newline = piece:match(".*()\n")
      if last_newline and last_newline > #piece / 2 then
        chunks[#chunks + 1] = piece:sub(1, last_newline)
        start = start + last_newline
        local suffix = text:sub(start, pos - 1)
        chunk_units = 0
        for _, code in utf8.codes(suffix) do chunk_units = chunk_units + (code > 65535 and 2 or 1) end
      else
        chunks[#chunks + 1] = piece
        start, chunk_units = pos, 0
      end
    end
    chunk_units = chunk_units + width
  end
  if start <= #text then chunks[#chunks + 1] = text:sub(start) end
  return chunks
end

local function deliver_text(token, chat_id, raw, reply_markup)
  local text = trim(raw)
  if text == "" or token == nil or token == "" or chat_id == nil or tostring(chat_id) == "" then
    return { ok = false, error = "empty_text", text = "Пустой текст, токен или чат." }
  end
  local chunks, err = telegram_chunks(text)
  if not chunks then return { ok = false, error = "invalid_text", text = err } end
  local ids = {}
  for i, part in ipairs(chunks) do
    local payload = { chat_id = tostring(chat_id), text = part, link_preview_options = { is_disabled = true },
      disable_notification = cfg.silent_notifications }
    if type(reply_markup) == "table" and i == 1 then payload.reply_markup = reply_markup end
    local data, terr = telegram_json("sendMessage", payload, token, cfg.timeout_ms)
    if not data then
      local detail = terr
      if i > 1 then detail = "Доставлено " .. tostring(i - 1) .. " из " .. tostring(#chunks) .. " частей. " .. terr .. " Полная отправка автоматически не повторялась." end
      return { ok = false, error = "telegram_error", text = detail, sent_parts = i - 1,
        total_parts = #chunks, failed_part = i, message_ids = ids }
    end
    ids[#ids + 1] = message_id_from(data)
  end
  return { ok = true, text = "Отправил в Telegram.", message_id = ids[1], message_ids = ids,
    sent_parts = #chunks, total_parts = #chunks }
end

local function send_text_to(token, chat_id, raw, reply_markup)
  local result = deliver_text(token, chat_id, raw, reply_markup)
  if not result.ok then log_safe("Telegram: ошибка отправки: " .. clean_error(result.text)) end
  return result.ok, result.text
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
  if not data then
    if tostring(err or ""):lower():find("message is not modified", 1, true) then
      return true, nil
    end
    return false, err
  end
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
  local ok, err = configured()
  if not ok then return { ok = false, error = "not_configured", text = err } end
  local result = deliver_text(cfg.bot_token, cfg.chat_id, raw)
  set_status(result.ok and "Telegram: отправлено" or "Telegram: ошибка")
  return result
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

local function send_document_to_tg(filename, content, caption, token, chat_id)
  if not token then
    local ok_cfg, cfg_err = configured()
    if not ok_cfg then return { ok = false, error = "not_configured", text = cfg_err } end
    token, chat_id = cfg.bot_token, cfg.chat_id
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
  add_field("chat_id", chat_id)
  if cfg.silent_notifications then add_field("disable_notification", "true") end
  if cap ~= "" then add_field("caption", cap) end
  parts[#parts + 1] = "--" .. boundary .. "\r\n"
  parts[#parts + 1] = 'Content-Disposition: form-data; name="document"; filename="'
    .. safe_name .. '"\r\n'
  parts[#parts + 1] = "Content-Type: " .. mime .. "\r\n\r\n"
  parts[#parts + 1] = body_content .. "\r\n"
  parts[#parts + 1] = "--" .. boundary .. "--\r\n"
  local body = table.concat(parts)
  local url = TELEGRAM_BASE .. token .. "/sendDocument"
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
local search_and_send
local compact_search
local extra_voice
local queue_search

local function is_now_playing_query(norm)
  if norm == "" then return false end
  if norm == "шазам" or norm == "shazam"
      or norm:match("^не ?шазам$") or norm:match("^не ?shazam$")
      or norm == "включи шазам" or norm == "включи shazam" then return true end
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

local function lower_cyr(raw)
  local upper = {"А","Б","В","Г","Д","Е","Ё","Ж","З","И","Й","К","Л","М","Н","О","П","Р","С","Т","У","Ф","Х","Ц","Ч","Ш","Щ","Ъ","Ы","Ь","Э","Ю","Я"}
  local lower = {"а","б","в","г","д","е","ё","ж","з","и","й","к","л","м","н","о","п","р","с","т","у","ф","х","ц","ч","ш","щ","ъ","ы","ь","э","ю","я"}
  local text = tostring(raw or ""):lower()
  for i, letter in ipairs(upper) do text = text:gsub(letter, lower[i]) end
  return text
end

local function raw_command(raw)
  local text = trim(raw)
  local low = lower_cyr(text)
  for _, wake in ipairs({"джарвис", "jarvis", "алиса"}) do
    if low:sub(1, #wake) == wake and low:sub(#wake + 1, #wake + 1):match("[%s%p]") then
      text = trim(text:sub(#wake + 1):gsub("^[%s%p]+", ""))
      break
    end
  end
  return text, lower_cyr(text)
end

local function handle_command(raw_text)
  local norm = normalize(raw_text)
  if norm == "" then return nil end

  if is_now_playing_query(norm) then
    local result = send_now_playing()
    return result.text
  end

  if extra_voice then
    local response = extra_voice(raw_text)
    if response ~= nil then return response end
  end

  local original, original_low = raw_command(raw_text)
  local text_payload = extract_after_prefix(original_low, TEXT_PREFIXES)
  if text_payload ~= nil then
    text_payload = original:sub(#original_low - #text_payload + 1)
  else
    text_payload = extract_after_prefix(norm, TEXT_PREFIXES)
  end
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

local function mute_left_seconds()
  local until_ms, now = tonumber(store_get("mute_until_ms")), now_ms()
  if not until_ms or not now or now < 946684800000 or until_ms <= now then return 0 end
  return math.ceil((until_ms - now) / 1000)
end

local function speak_text(text)
  if mute_left_seconds() > 0 then return false, "озвучка пульта временно отключена командой /mute" end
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
    local detail = clean_error(res.error or "ассистент не ответил")
    if detail:find("503", 1, true) or detail:find("UNAVAILABLE", 1, true) then
      return nil, "ИИ временно недоступен. Повтори запрос позже. Команда автоматически не повторялась."
    end
    if detail:find("429", 1, true) then return nil, "ИИ ограничил запросы. Подожди и повтори позже." end
    return nil, detail
  end
  local answer = trim(tostring(res.answer or ""))
  if answer == "" then
    return nil, "ассистент вернул пустой ответ"
  end
  return answer, nil
end

send_now_playing = function(token, chat_id)
  local answer, err = ask_jarvis("что сейчас играет", false)
  if not answer then
    return {
      ok = false,
      error = "ask_failed",
      text = "Не_Shazam: не удалось узнать, что играет: " .. tostring(err),
    }
  end
  store_set("last_track", { text = answer, at = now_ms() or 0 })
  local message = "🎵 Не_Shazam\n" .. utf8_truncate(answer, 3800)
  local res = token and deliver_text(token, chat_id, message) or send_text(message)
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

local function plugin_reply_result(reply)
  if type(reply) ~= "table" then
    return nil, "некорректный ответ плагина"
  end
  if reply.ok ~= true then
    local code = reply.code and (" [" .. tostring(reply.code) .. "]") or ""
    local raw = clean_error(reply.error or "плагин не ответил")
    return nil, raw .. code
  end
  if type(reply.result) == "table" and reply.result.ok == false then
    return nil, clean_error(reply.result.text or reply.result.error or "плагин вернул ошибку")
  end
  return reply.result, nil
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
  return plugin_reply_result(reply)
end

local function call_plugin_tool_async(plugin_id, tool_name, args, timeout_ms, callback)
  if type(jarvis) ~= "table" or type(jarvis.plugins) ~= "table"
      or type(jarvis.plugins.call_async) ~= "function" then
    return nil, "jarvis.plugins.call_async недоступен"
  end
  local opts = {}
  if type(timeout_ms) == "number" and timeout_ms >= 1000 then
    opts.timeout_ms = math.floor(timeout_ms)
  end
  local ok, request_id = pcall(jarvis.plugins.call_async, plugin_id, tool_name, args or {}, opts,
    function(reply)
      local result, err = plugin_reply_result(reply)
      local ok_cb, cb_err = pcall(callback, result, err)
      if not ok_cb then
        log_safe("ошибка обработки ответа плагина " .. tostring(plugin_id) .. ": " .. clean_error(cb_err))
      end
    end)
  if not ok then return nil, clean_error(request_id) end
  if request_id == nil then return nil, "плагин не принял асинхронный вызов" end
  return request_id, nil
end

local function safe_http_url(raw)
  if type(raw) ~= "string" or #raw > 2048 or raw:find("[%s%c]") then return nil end
  local host = raw:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/?#]+)")
  if not host or host == "" or host:find("@", 1, true) then return nil end
  return raw
end

local function rows_from_result_table(value)
  if type(value) ~= "table" then return nil end
  if type(value.results) == "table" then return value.results end
  if type(value.sources) == "table" then return value.sources end
  if #value > 0 then return value end
  return nil
end

local function search_rows(result)
  if type(result) == "table" then
    local rows = rows_from_result_table(result)
    if rows then return rows end
    result = result.text or result.content
  end
  if type(result) ~= "string" or #result > 131072 then return nil end
  -- internet-search 1.0.0 returns instructions followed by a JSON array on
  -- the last line. First try the whole string, then that trailing JSON.
  local ok, decoded = pcall(jarvis.json.decode, result)
  if ok then
    local rows = rows_from_result_table(decoded)
    if rows then return rows end
  end
  local at = result:find("\n%[%s*{", 1)
  if at then at = at + 1 else at = result:find("%[%s*{") end
  if not at then return nil end
  ok, decoded = pcall(jarvis.json.decode, result:sub(at))
  if ok then return rows_from_result_table(decoded) end
  return nil
end

local function plain_source(raw, max_chars)
  local text = tostring(raw or ""):gsub("[%c]", " "):gsub("%s+", " ")
  return utf8_truncate(trim(text), max_chars)
end

search_and_send = function(query, token, chat_id, compact)
  query = trim(tostring(query or ""))
  if query == "" then return { ok = false, error = "empty_query", text = "Укажи тему: /search YaJarvis GitHub" } end
  local length = utf8.len(query)
  if not length or length > 250 then return { ok = false, error = "invalid_query", text = "Запрос должен содержать до 250 символов корректного UTF-8." } end
  if not token then
    local ready, err = configured()
    if not ready then return { ok = false, error = "not_configured", text = err } end
    token, chat_id = cfg.bot_token, cfg.chat_id
  end
  local result, err = call_plugin_tool("internet-search", "internet_search", { query = query, kind = "web" }, 18000)
  if result == nil then
    return { ok = false, error = "search_unavailable", text = "Не удалось выполнить поиск. Проверь, что плагин «Поиск в интернете» включён и имеет доступ к сети. " .. tostring(err) }
  end
  local rows = search_rows(result)
  if not rows or #rows == 0 then
    return { ok = false, error = "no_results", text = "Поиск не вернул пригодных результатов. Это не означает, что сайт или информация не существуют. Попробуй уточнить запрос." }
  end
  if compact then return compact_search(query, token, chat_id, rows) end
  local lines = { "Результаты поиска: " .. query, "Ниже — выдержки источников, без пересказа ИИ и без независимой проверки." }
  local seen, count, links = {}, 0, 0
  for _, row in ipairs(rows) do
    if type(row) == "table" then
      local url = safe_http_url(row.url) or safe_http_url(row.origin)
      local excerpt = plain_source(row.paragraph or row.excerpt or row.snippet or row.description, 600)
      local title = plain_source(row.title or row.headline or row.page_title or row.source, 160)
      local key = url or (title .. "\n" .. excerpt)
      if (url or excerpt ~= "") and not seen[key] then
        seen[key] = true
        count = count + 1
        lines[#lines + 1] = "\n" .. tostring(count) .. ". " .. (title ~= "" and title or "Источник")
        if excerpt ~= "" then lines[#lines + 1] = excerpt end
        if url then lines[#lines + 1] = url; links = links + 1
        else lines[#lines + 1] = "Источник: " .. plain_source(row.source, 120) .. " (ссылка не предоставлена поиском)" end
        if count >= 4 then break end
      end
    end
  end
  if count == 0 then return { ok = false, error = "no_results", text = "Поиск не вернул пригодных ссылок или выдержек. Уточни запрос." } end
  local sent = deliver_text(token, chat_id, table.concat(lines, "\n"))
  if not sent.ok then return sent end
  sent.sources_count, sent.links_count = count, links
  sent.text = "Отправил результаты поиска в Telegram: " .. tostring(count) .. " источника, " .. tostring(links) .. " ссылки."
  set_status("Telegram: поиск отправлен")
  return sent
end

-- Режим хранится отдельно для каждого чата, иначе /cmd из одной группы
-- переключал бы озвучку в остальных чатах. Старые глобальные ключи
-- mode/mode_until один раз переносятся в чат из настроек.
local function mode_store_key(chat_id)
  local id = trim(tostring(chat_id or ""))
  if id == "" then return "mode" end
  return "mode:" .. id
end

local function migrate_legacy_mode(chat_id)
  if store_get("mode") == nil then return end
  local key = mode_store_key(chat_id)
  if key == "mode" then return end
  local legacy_mode = trim(tostring(store_get("mode") or ""))
  local legacy_until = store_get("mode_until")
  store_set("mode", nil)
  store_set("mode_until", nil)
  if legacy_mode == MODE_CMD or legacy_mode == MODE_SAY then
    store_set(key, legacy_mode)
    store_set(key .. ":until", legacy_until)
  end
end

local function current_mode_mode(chat_id)
  local now = now_ms()
  migrate_legacy_mode(chat_id)
  local key = mode_store_key(chat_id)
  local mode = trim(tostring(store_get(key) or ""))
  if mode ~= MODE_CMD and mode ~= MODE_SAY then
    if store_get(key) ~= nil then
      store_set(key, nil)
      store_set(key .. ":until", nil)
    end
    return MODE_SAY
  end
  if mode == MODE_CMD then
    local until_ms = tonumber(store_get(key .. ":until"))
    if now == nil or until_ms == nil or until_ms <= now then
      store_set(key, nil)
      store_set(key .. ":until", nil)
      return MODE_SAY
    end
  end
  return mode
end

local function set_mode(mode, chat_id)
  migrate_legacy_mode(chat_id)
  local key = mode_store_key(chat_id)
  if mode == MODE_CMD then
    local now = now_ms() or 0
    store_set(key, MODE_CMD)
    store_set(key .. ":until", now + MODE_CMD_DURATION_MS)
    return MODE_CMD, now + MODE_CMD_DURATION_MS
  end
  store_set(key, nil)
  store_set(key .. ":until", nil)
  return MODE_SAY, nil
end

local function mode_summary(chat_id)
  local mode = current_mode_mode(chat_id)
  if mode == MODE_CMD then
    local until_ms = tonumber(store_get(mode_store_key(chat_id) .. ":until"))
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

local macro_cache, macro_cache_at, macro_cache_ttl = nil, nil, 60000
local macro_cache_fetching = false
local function fetch_macro_list()
  local now = now_ms()
  local cache = macro_cache
  local fresh = cache and now and macro_cache_at and now >= macro_cache_at
    and now - macro_cache_at < macro_cache_ttl
  if not fresh and not macro_cache_fetching then
    -- Не ждём voice-macros синхронно: если в этот момент выполняется макрос
    -- с шагом tg, он вызывает tg-sender.send, и ядро запретит взаимную
    -- блокировку. Асинхронный запрос не держит вызов плагина открытым.
    macro_cache_fetching = true
    local request_id, err = call_plugin_tool_async("voice-macros", "macro_list", {},
      MACRO_LIST_TIMEOUT_MS, function(res, fetch_err)
        macro_cache_fetching = false
        local at = now_ms()
        if res then
          macro_cache, macro_cache_at, macro_cache_ttl = macro_items_from(res), at, 60000
        else
          log_safe("не удалось получить макросы voice-macros: " .. tostring(fetch_err))
          macro_cache = macro_cache or {}
          macro_cache_at, macro_cache_ttl = at, 15000
        end
      end)
    if request_id == nil then
      macro_cache_fetching = false
      log_safe("не удалось запросить макросы voice-macros: " .. tostring(err))
      macro_cache = cache or {}
      macro_cache_at, macro_cache_ttl = now, 15000
    end
  end
  return cache or {}
end

local function actions_menu_text(chat_id)
  local mode = current_mode_mode(chat_id)
  local lines = { "Управление колонкой YaJarvis", "Режим: " .. mode_summary(chat_id) }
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
  local macro_count = 0
  for _, m in ipairs(macros) do
    if macro_count >= MAX_MACRO_BUTTONS then break end
    if m.enabled and #m.id <= 58 then
      macro_count = macro_count + 1
      local label = m.name
      if utf8_len(label) > 28 then label = utf8_truncate(label, 27) .. "…" end
      rows[#rows + 1] = {
        { text = label, callback_data = "macro:" .. m.id },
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
  if prompt == "" then send_text_to(token, chat_id, "Пустая команда."); return end
  local answer, err = ask_jarvis(prompt, false)
  if not answer then
    send_text_to(token, chat_id, (source_label or "Команда") .. ": не удалось выполнить.\n" .. tostring(err))
    return
  end
  local ok_say, say_err = speak_text(answer)
  local response = "Ответ Джарвиса:\n" .. answer
  if not ok_say then response = response .. "\n\nНе удалось озвучить: " .. clean_error(say_err) end
  local delivered, terr = send_text_to(token, chat_id, response)
  if not delivered then
    log_safe("Ответ Джарвиса не доставлен: " .. clean_error(terr))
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

local function handle_macro_result(res, err, id, token, chat_id)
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

local function run_macro_callback(macro_id, token, chat_id)
  local id = trim(tostring(macro_id or ""))
  if id == "" then
    send_text_to(token, chat_id, "Не указан макрос.")
    return
  end
  local args = { name = id, id = id }
  local can_async = type(jarvis) == "table" and type(jarvis.plugins) == "table"
    and type(jarvis.plugins.call_async) == "function"
  if can_async then
    local request_id, err = call_plugin_tool_async("voice-macros", "macro_run", args,
      MACRO_RUN_TIMEOUT_MS, function(res, callback_err)
        handle_macro_result(res, callback_err, id, token, chat_id)
      end)
    if request_id ~= nil then return end
    send_text_to(token, chat_id, "Не удалось запустить макрос «" .. id .. "»: " .. tostring(err))
    return
  end
  -- Старое ядро без call_async: остаётся синхронный вызов.
  local res, err = call_plugin_tool("voice-macros", "macro_run", args, MACRO_RUN_TIMEOUT_MS)
  handle_macro_result(res, err, id, token, chat_id)
end

local function command_text_arg(text)
  local rest = trim(tostring(text or ""):gsub("^%S+", "", 1))
  return rest
end

-- Лёгкие дополнения пульта: короткий поиск, заметки, задачи и радио.
local notes, notes_seq = nil, nil
local last_searches, search_seq = {}, 0
local search_job = nil
local NOTE_LIMIT = 40

local function timestamp_utc()
  local ms = now_ms()
  if not ms or ms < 946684800000 then return "время не синхронизировано" end
  local seconds = math.floor(ms / 1000)
  local day = math.floor(seconds / 86400)
  local z = day + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local year = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local month = mp + (mp < 10 and 3 or -9)
  if month <= 2 then year = year + 1 end
  return string.format("%04d-%02d-%02d %02d:%02d UTC", year, month, d,
    math.floor(seconds % 86400 / 3600), math.floor(seconds % 3600 / 60))
end

local function load_notes()
  if notes then return notes end
  local saved = store_get("later_v1")
  notes = type(saved) == "table" and saved or {}
  notes_seq = tonumber(store_get("later_seq")) or 0
  return notes
end

local function save_note(chat_id, text, kind)
  text = trim(tostring(text or ""))
  local len = utf8.len(text)
  if not len or len == 0 or len > 6000 then return nil, "Заметка должна содержать от 1 до 6000 символов." end
  load_notes()
  local chat_notes = 0
  for _, value in ipairs(notes) do
    if type(value) == "table" and value.chat == tostring(chat_id) then chat_notes = chat_notes + 1 end
  end
  if chat_notes >= NOTE_LIMIT then
    return nil, "В этом чате уже 40 записей. Удали ненужные через /forget номер."
  end
  notes_seq = notes_seq + 1
  local item = { id = tostring(notes_seq), chat = tostring(chat_id), text = text, kind = kind or "note", time = timestamp_utc() }
  local next_notes = {}
  for i, value in ipairs(notes) do next_notes[i] = value end
  next_notes[#next_notes + 1] = item
  if not store_set("later_seq", notes_seq) or not store_set("later_v1", next_notes) then
    return nil, "Не удалось сохранить запись в хранилище колонки."
  end
  notes = next_notes
  return item
end

local function notes_text(chat_id)
  local lines = { "На потом — записи этого чата:" }
  for _, item in ipairs(load_notes()) do
    if type(item) == "table" and item.chat == tostring(chat_id) then
      local body = tostring(item.text or "")
      local preview = utf8_truncate(body, 280)
      if preview ~= body then preview = preview .. "…" end
      lines[#lines + 1] = "\n№" .. tostring(item.id) .. " · " .. tostring(item.time or "") .. "\n" .. preview
    end
  end
  if #lines == 1 then return "На потом пока ничего нет. Сохранить: /later текст" end
  lines[#lines + 1] = "\nПолный текст: /show номер. Удалить: /forget номер"
  return table.concat(lines, "\n")
end

local function show_note(chat_id, id)
  for _, item in ipairs(load_notes()) do
    if type(item) == "table" and item.chat == tostring(chat_id) and item.id == tostring(id) then
      return "№" .. tostring(item.id) .. " · " .. tostring(item.time or "") .. "\n" .. tostring(item.text or "")
    end
  end
  return "Запись с таким номером в этом чате не найдена."
end

local function forget_note(chat_id, id)
  local next_notes, found = {}, false
  for _, item in ipairs(load_notes()) do
    if type(item) == "table" and item.chat == tostring(chat_id) and item.id == tostring(id) then found = true
    else next_notes[#next_notes + 1] = item end
  end
  if not found then return "Запись с таким номером в этом чате не найдена." end
  if not store_set("later_v1", next_notes) then return "Не удалось удалить запись." end
  notes = next_notes
  return "Запись №" .. tostring(id) .. " удалена."
end

local function plugin_directory()
  if type(jarvis.plugins) ~= "table" or type(jarvis.plugins.list) ~= "function" then return {}, false end
  local ok, result = pcall(jarvis.plugins.list)
  if not ok or type(result) ~= "table" then return {}, false end
  local map = {}
  for _, item in ipairs(result) do
    if type(item) == "table" and type(item.id) == "string" then map[item.id] = item end
  end
  return map, true
end

local function has_tool(directory, id, name)
  local item = directory[id]
  if type(item) ~= "table" or type(item.tools) ~= "table" then return false end
  for _, tool in ipairs(item.tools) do if type(tool) == "table" and tool.name == name then return true end end
  return false
end

local function remember_search(chat_id, text)
  search_seq = search_seq + 1
  local id = tostring(search_seq)
  local now = now_ms() or 0
  last_searches[id] = { chat = tostring(chat_id), text = text, at = now }
  for key, item in pairs(last_searches) do
    if tonumber(key) < search_seq - 12 or now < item.at or now - item.at > 900000 then last_searches[key] = nil end
  end
  return { inline_keyboard = { { { text = "На потом", callback_data = "later:add:" .. id } } } }
end

queue_search = function(query)
  local ready, err = configured()
  if not ready then return err end
  if not utf8.len(query) or utf8.len(query) == 0 or utf8.len(query) > 250 then return "Назови короткую тему поиска, до 250 символов." end
  if search_job then return "Один поиск уже выполняется. Дождись результата в Telegram." end
  local token, chat_id = cfg.bot_token, cfg.chat_id
  local job = {}
  search_job = job
  local tid = timer_after(100, function()
    if search_job ~= job then return end
    if cfg.bot_token ~= token or cfg.chat_id ~= chat_id then search_job = nil; return end
    local ok, result = pcall(search_and_send, query, token, chat_id, true)
    search_job = nil
    if not ok then result = { ok = false, text = "Не удалось завершить поиск. Проверь журнал плагина." } end
    if result.ok then
      speak_text("Нашёл, отправил в Telegram.")
    else
      send_text_to(token, chat_id, result.text)
      speak_text("Поиск или отправка не удались. Подробности в Telegram.")
    end
  end)
  if not tid then search_job = nil; return "Не удалось запустить фоновый поиск: нужны таймеры YaJarvis." end
  return "Ищу, результат пришлю в Telegram."
end

compact_search = function(query, token, chat_id, rows)
  for _, row in ipairs(rows) do
    if type(row) == "table" then
      local url = safe_http_url(row.url) or safe_http_url(row.origin)
      if url then
        local title = plain_source(row.title or row.headline or row.page_title or row.source, 140)
        local excerpt = plain_source(row.paragraph or row.excerpt or row.snippet or row.description, 320)
        local text = (title ~= "" and title or query) .. (excerpt ~= "" and ("\n" .. excerpt) or "") .. "\n" .. url
          .. "\n\nВыдержка источника; соответствие запросу нужно проверить."
        local markup = remember_search(chat_id, text)
        local sent = deliver_text(token, chat_id, text, markup)
        if sent.ok then sent.text = "Нашёл, отправил в Telegram."; sent.sources_count = 1; sent.links_count = 1 end
        return sent
      end
    end
  end
  return { ok = false, error = "no_links", text = "Поиск не предоставил пригодной HTTP(S)-ссылки. Адрес не придумываю; попробуй уточнить тему." }
end

local function capture_moment(token, chat_id)
  local answer, err = ask_jarvis("что сейчас играет", false)
  if not answer then return "Не удалось узнать текущий трек: " .. tostring(err) end
  store_set("last_track", { text = answer, at = now_ms() or 0 })
  local low = lower_cyr(answer)
  if low:find("ничего не играет", 1, true) or low:find("музыка не играет", 1, true) then return answer end
  local text = "Музыкальный момент — ответ колонки, без независимой проверки:\n" .. answer .. "\n\nПоиск в Яндекс Музыке (это поисковая ссылка, не подтверждённый трек):\nhttps://music.yandex.ru/search?text=" .. url_encode(answer)
  local item, save_err = save_note(chat_id, text, "music")
  if not item then return save_err end
  local sent = deliver_text(token, chat_id, "Сохранено №" .. item.id .. " · " .. item.time .. "\n" .. text)
  if not sent.ok then return "Момент сохранён в /later, но сообщение не доставлено: " .. sent.text end
  return nil
end

local function health_text()
  local directory, known = plugin_directory()
  local lines = { "Состояние пульта", "Это проверка доступных API, не тест воспроизведения или внешней сети.",
    "Telegram-настройки: " .. (configured() and "заполнены" or "не заполнены"),
    "Команды ядра: " .. (type(jarvis.ask) == "function" and "API доступен" or "API недоступен"),
    "Прослушивание: " .. (cfg.listen_enabled and "включено" or "выключено") }
  if known then
    for _, id in ipairs({ "internet-search", "todo", "radio", "voice-macros", "doh-checker", "ping-checker" }) do
      lines[#lines + 1] = id .. ": " .. (directory[id] and "запущен, инструменты доступны" or "не найден среди доступных инструментов")
    end
  else lines[#lines + 1] = "Список плагинов сейчас недоступен." end
  lines[#lines + 1] = "Внешнюю сеть проверяют /ping и /doh. ИИ может быть недоступен независимо от пульта."
  return table.concat(lines, "\n")
end

local function last_track_cached()
  local cached = store_get("last_track")
  if type(cached) == "table" and type(cached.text) == "string" and cached.text ~= "" then
    return cached.text
  end
  return nil
end

local function refresh_last_track()
  local answer, err = ask_jarvis("что сейчас играет", false)
  if not answer then return nil, err end
  store_set("last_track", { text = answer, at = now_ms() or 0 })
  return answer, nil
end

local function state_markup()
  return {
    inline_keyboard = {
      { { text = "🔄 Обновить", callback_data = "state:refresh" }, { text = "⏸ Пауза", callback_data = "eco:pause" } },
      { { text = "⏭ Дальше", callback_data = "eco:next" }, { text = "🔉 Тише", callback_data = "eco:vol_down" } },
      { { text = "🔊 Громче", callback_data = "eco:vol_up" }, { text = "🎛 Пульт", callback_data = "state:panel" } },
    },
  }
end

local function state_message(chat_id, refresh)
  local track, track_err = nil, nil
  if refresh then
    track, track_err = refresh_last_track()
    if not track then track = last_track_cached() end
  else
    track = last_track_cached()
  end
  local note_count = 0
  for _, item in ipairs(load_notes()) do
    if type(item) == "table" and item.chat == tostring(chat_id) then note_count = note_count + 1 end
  end
  local mute_left = mute_left_seconds()
  local lines = {
    "Состояние колонки",
    "Прослушивание Telegram: " .. (cfg.listen_enabled and "включено" or "выключено"),
    "Режим: " .. mode_summary(chat_id),
    "Озвучка пульта: " .. (mute_left > 0 and ("выключена на ~" .. math.ceil(mute_left / 60) .. " мин") or "включена"),
    "Заметок в этом чате: " .. tostring(note_count),
    "Сейчас играет: " .. (track and utf8_truncate(track, 500) or "нет данных — нажми «Обновить»"),
  }
  if track_err then
    lines[#lines + 1] = "Обновить трек не удалось: " .. clean_error(track_err)
  end
  return table.concat(lines, "\n"), state_markup()
end

local function todo_prepare()
  local directory, known = plugin_directory()
  if known then
    local item = directory["todo"]
    if type(item) ~= "table" then
      return false, "Плагин «Список дел» (todo) не установлен или выключен. Установи отдельный плагин todo (justvladcreate/yajarvis-plugin-todo) и включи его. "
        .. "Заметки /later работают без него."
    end
    if not has_tool(directory, "todo", "todo") then
      return false, "Плагин «Список дел» найден, но у него нет инструмента todo. Обнови плагин todo (нужна версия 1.0.0+) или проверь, что он запущен."
    end
  end
  return true, nil
end

local function todo_result_text(result)
  if type(result) == "string" then return result end
  if type(result) == "table" then return tostring(result.text or result.message or "Ответ получен, но формат неизвестен.") end
  return "Плагин списка дел вернул неизвестный ответ."
end

local function todo_action(action, text)
  if action ~= "list" and action ~= "add" and action ~= "complete" and action ~= "remove" then
    return "Используй /todo, /todo add текст, /todo done текст или кнопки под списком."
  end
  if action ~= "list" and (trim(text) == "" or #text > 240) then return "Назови дело коротко: до 240 байт UTF-8 (ограничение плагина todo)." end
  local ready, prepare_err = todo_prepare()
  if not ready then return prepare_err end
  local result, err = call_plugin_tool("todo", "todo", { action = action, text = text or "" }, 5000)
  if result == nil then
    return "Не удалось выполнить действие списка дел: " .. tostring(err)
      .. "\nПроверь, что плагин todo включён и совместим с ядром."
  end
  return todo_result_text(result)
end

local function parse_todo_items(text)
  local names = {}
  if type(text) ~= "string" then return names end
  local body = text:match("^[^:]+:%s*(.+)$")
  if not body then return names end
  body = trim(body):gsub("%s*…%s*и ещё.*$", "")
  body = trim(body):gsub("%.$", "")
  if not body:match("^%d+%)%s*") then return names end
  local rest = body:gsub("^%d+%)%s*", "", 1)
  rest = rest:gsub(";%s*%d+%)%s*", "\1")
  for piece in (rest .. "\1"):gmatch("(.-)\1") do
    local name = trim(piece)
    if name ~= "" then names[#names + 1] = name end
  end
  return names
end

local function todo_store_key(chat_id)
  return "todo:" .. tostring(chat_id)
end

local todo_gen_seq = 0
local function todo_next_gen()
  todo_gen_seq = todo_gen_seq + 1
  local base = now_ms() or random_seed()
  return tostring(base) .. "-" .. tostring(todo_gen_seq)
end

local function todo_list_message(chat_id)
  local ready, prepare_err = todo_prepare()
  if not ready then return prepare_err end
  local result, err = call_plugin_tool("todo", "todo", { action = "list", text = "" }, 5000)
  if result == nil then
    return "Не удалось выполнить действие списка дел: " .. tostring(err)
      .. "\nПроверь, что плагин todo включён и совместим с ядром."
  end
  local text = todo_result_text(result)
  local names = parse_todo_items(text)
  if #names == 0 then return text end
  local gen = todo_next_gen()
  if not store_set(todo_store_key(chat_id), { gen = gen, names = names }) then
    return text .. "\n\nНе удалось сохранить список для кнопок. Используй /todo done текст."
  end
  local rows = {}
  for i, name in ipairs(names) do
    local label = name
    if utf8_len(label) > 28 then label = utf8_truncate(label, 27) .. "…" end
    rows[#rows + 1] = {
      { text = "✅ " .. label, callback_data = "todo:done:" .. gen .. ":" .. tostring(i) },
      { text = "🗑", callback_data = "todo:del:" .. gen .. ":" .. tostring(i) },
    }
  end
  return text, { inline_keyboard = rows }
end

local function todo_handle_button(kind, gen, index, token, chat_id, cq_id, message_id)
  local saved = store_get(todo_store_key(chat_id))
  local name = nil
  if type(saved) == "table" and saved.gen == gen and type(saved.names) == "table" then
    name = saved.names[tonumber(index)]
  end
  if type(name) ~= "string" or name == "" then
    answer_callback_query(token, cq_id, "Список обновился", true)
  else
    local action = kind == "done" and "complete" or "remove"
    local result_text = todo_action(action, name)
    local toast = trim(tostring(result_text or "")):gsub("[\r\n]+", " ")
    answer_callback_query(token, cq_id, utf8_truncate(toast ~= "" and toast or "Готово", 190))
  end
  local text, markup = todo_list_message(chat_id)
  if message_id ~= nil then
    if not edit_message_text(token, chat_id, message_id, text, markup) then
      send_text_to(token, chat_id, text, markup)
    end
  else
    send_text_to(token, chat_id, text, markup)
  end
end

local function public_stream_url(url)
  url = safe_http_url(url)
  if not url then return nil end
  local host = lower_cyr(url:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/?#]+)") or ""):match("^([^:]+)") or ""
  if host == "localhost" or not host:find("%.") or host:find("%.local$") or host:find("%.internal$") or host:find("^127%.") or host:find("^10%.") or host:find("^192%.168%.") or host:find("^169%.254%.") or host:find("^0%.") or host:find("%[", 1) then return nil end
  local second = tonumber(host:match("^172%.(%d+)%."))
  if second and second >= 16 and second <= 31 then return nil end
  return url
end

local function parse_m3u(body, selected)
  if type(body) ~= "string" or #body > 262144 or not utf8.len(body) then return nil, "M3U должен быть UTF-8 и не больше 256 КБ." end
  if body:find("#EXT%-X%-") then return nil, "Это HLS-поток, а не список радиостанций для импорта." end
  body = body:gsub("^\239\187\191", ""):gsub("\r\n", "\n")
  if not body:find("^#EXTM3U") then return nil, "Нет заголовка #EXTM3U. Список не заменён." end
  local stations, seen, name, genre, overflow = {}, {}, nil, nil, false
  local wanted = {}
  if type(selected) == "table" then for _, value in ipairs(selected) do wanted[lower_cyr(value)] = true end end
  local filter = next(wanted) ~= nil
  for line in (body .. "\n"):gmatch("([^\n]*)\n") do
    line = trim(line)
    if line:sub(1, 8) == "#EXTINF:" then
      local quoted, comma = false, nil
      for i = 9, #line do
        local c = line:sub(i, i)
        if c == '"' then quoted = not quoted elseif c == "," and not quoted then comma = i; break end
      end
      name = comma and plain_source(line:sub(comma + 1), 120) or nil
      genre = line:match('group%-title="([^"]*)"')
    elseif line ~= "" and line:sub(1, 1) ~= "#" then
      local url = public_stream_url(line)
      local path = url and (url:match("^[^?#]+") or url):lower() or ""
      if name and name ~= "" and url and not path:match("%.m3u$") and not path:match("%.pls$") and not seen[url] then
        if not filter or wanted[lower_cyr(name)] then
          seen[url] = true
          if #stations < 100 then stations[#stations + 1] = { name = name, url = url, genre = plain_source(genre or "", 120) }
          else overflow = true end
        end
      end
      name, genre = nil, nil
    end
  end
  if #stations == 0 then return nil, "В M3U нет пригодных названий и HTTP(S)-потоков." end
  return stations, nil, overflow
end

local function import_radio(url, token, chat_id, selected)
  if not safe_http_url(url) or not url:match("^https://raw%.githubusercontent%.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/.+") or url:find("..", 1, true) then
    return "Нужна прямая HTTPS-ссылка на M3U с raw.githubusercontent.com."
  end
  local ok, reply = pcall(jarvis.fetch, url, { method = "GET", timeout_ms = 7000 })
  if not ok or type(reply) ~= "table" or tonumber(reply.status) ~= 200 then return "Не удалось скачать M3U. Существующий список не изменён." end
  local stations, err, overflow = parse_m3u(reply.body, selected)
  if not stations then return err end
  if not store_set("radio_catalog_v1", stations) then return "Не удалось сохранить список радио." end
  local encoded, body = pcall(jarvis.json.encode, stations)
  if not encoded then return "Список сохранён, но не удалось сформировать JSON." end
  local sent = send_document_to_tg("radio-stations.json", body,
    "Импортируй этот JSON в настройки отдельного плагина Радио. Ссылки не проверены воспроизведением.", token, chat_id)
  if not sent.ok then return "Список сохранён; файл не доставлен: " .. tostring(sent.text) end
  return "Подготовлено " .. #stations .. " станций" .. (overflow and " (первые 100)" or "") .. ". JSON отправлен. Проверь список, импортируй в отдельный плагин «Радио» и проверь воспроизведение."
end

local RADIO_MAX_BUTTONS = 30

local function radio_clean_text(raw)
  local text = trim(tostring(raw or "")):gsub("\r\n", "\n")
  local cut = text:find("\nЕсли человек не просил перечислять", 1, true)
  if cut then text = trim(text:sub(1, cut - 1)) end
  return text
end

local function radio_parse_station(value)
  local text = trim(tostring(value or ""):gsub("%c", " "))
  local name, meta = text, nil
  local base, inside = text:match("^(.-)%s*%((.*)%)$")
  if base and inside and (inside:find("^синонимы:") or inside:find("^описание:")) then
    name, meta = trim(base), inside
  end
  local aliases, genre = {}, ""
  if meta then
    local alias_text = meta:match("синонимы:%s*(.-)%s*;%s*описание:")
      or meta:match("^синонимы:%s*(.-)%s*$")
    if alias_text then
      for item in (alias_text .. ","):gmatch("(.-),") do
        local alias = trim(item)
        if alias ~= "" then aliases[#aliases + 1] = alias end
      end
    end
    genre = trim(meta:match("описание:%s*(.-)%s*$") or "")
  end
  local search = lower_cyr(table.concat({ name, table.concat(aliases, " "), genre }, " "))
  return { name = name, aliases = aliases, genre = genre, search = search }
end

local function radio_parse_list(raw)
  local text = radio_clean_text(raw)
  local stations = {}
  local default_name = nil
  for line in (text .. "\n"):gmatch("(.-)\n") do
    local num, value = line:match("^%s*(%d+)%.%s+(.+)$")
    if num and #stations < 200 then
      local station = radio_parse_station(value)
      if station.name ~= "" then stations[#stations + 1] = station end
    else
      local d = line:match("Станция по умолчанию:%s*«([^»]+)»")
      if d then default_name = trim(d:gsub("%c", " ")) end
    end
  end
  return stations, default_name, text
end

local function radio_store_key(chat_id)
  return "radio:" .. tostring(chat_id)
end

local function radio_station_name(chat_id, index)
  if type(index) ~= "number" or index < 1 then return nil end
  local saved = store_get(radio_store_key(chat_id))
  if type(saved) ~= "table" or type(saved.names) ~= "table" then return nil end
  local name = saved.names[index]
  if type(name) ~= "string" then return nil end
  name = trim(name:gsub("%c", " "))
  if name == "" or not utf8.len(name) then return nil end
  if utf8.len(name) > 120 then name = trim(utf8_truncate(name, 120)) end
  return name
end

local function radio_fetch_stations()
  local directory, known = plugin_directory()
  local item = directory["radio"]
  if known and type(item) ~= "table" then
    return nil, "Плагин «Радио» не установлен или выключен. Установи отдельный плагин radio (например, yajarvis-plugin-radio от Shexovtsoff) и включи его. "
      .. "Потом проверь: /radio list. Пока списка нет, можно подготовить станции командой /radio import https://raw.githubusercontent.com/.../stations.m3u"
  end
  if known and type(item) == "table" then
    local has_list = false
    if type(item.tools) == "table" then
      for _, tool in ipairs(item.tools) do if type(tool) == "table" and tool.name == "radio_rs_list_stations" then has_list = true end end
    end
    if not has_list then
      return nil, "Плагин «Радио» найден, но у него нет инструмента radio_rs_list_stations. Обнови радио-плагин (нужна версия с этим инструментом) или проверь, что он запущен."
    end
  end
  local result, err = call_plugin_tool("radio", "radio_rs_list_stations", {}, 5000)
  if result == nil then
    return nil, "Не удалось получить список станций из плагина «Радио»: " .. tostring(err)
      .. "\nПроверь, что плагин radio включён и его версия совместима с ядром."
  end
  if type(result) ~= "string" then return nil, "Список получен; неизвестный формат ответа радиоплагина." end
  local stations, default_name, clean = radio_parse_list(result)
  if #stations == 0 then return nil, clean ~= "" and clean or "Список получен без станций." end
  return stations, default_name
end

local function radio_render(chat_id, stations, query, default_name)
  local names = {}
  for i, station in ipairs(stations) do names[i] = station.name end
  store_set(radio_store_key(chat_id), { names = names, at = now_ms() or 0 })
  local q = trim(tostring(query or ""))
  local selected, title = {}, nil
  if q ~= "" then
    local qn = lower_cyr(q)
    local words = {}
    for word in qn:gmatch("%S+") do words[#words + 1] = word end
    for i, station in ipairs(stations) do
      local matches = #words > 0
      for _, word in ipairs(words) do
        if not station.search:find(word, 1, true) then matches = false; break end
      end
      if matches then selected[#selected + 1] = { station = station, index = i } end
    end
    if #selected == 0 then return "Не нашёл станцию или жанр «" .. q .. "». Открой /radio list." end
    title = "Станции по запросу «" .. q .. "»:"
  else
    for i, station in ipairs(stations) do selected[#selected + 1] = { station = station, index = i } end
    title = "Радиостанции (нажми на станцию):"
  end
  local lines, rows = { title }, {}
  local shown = math.min(#selected, RADIO_MAX_BUTTONS)
  for i = 1, shown do
    local station = selected[i].station
    local genre = station.genre ~= "" and (" (" .. utf8_truncate(station.genre, 40) .. ")") or ""
    lines[#lines + 1] = i .. ". " .. station.name .. genre
  end
  if #selected > shown then
    lines[#lines + 1] = "Показаны первые " .. shown .. " из " .. #selected
      .. ". Остальные — через /radio название или уточни жанр."
  end
  if q == "" and default_name then lines[#lines + 1] = "Станция по умолчанию: «" .. default_name .. "»." end
  local row = {}
  for i = 1, shown do
    local entry = selected[i]
    local label = entry.station.name
    if utf8_len(label) > 28 then label = utf8_truncate(label, 27) .. "…" end
    row[#row + 1] = { text = label, callback_data = "rad:" .. tostring(entry.index) }
    if #row == 2 or i == shown then rows[#rows + 1] = row; row = {} end
  end
  return table.concat(lines, "\n"), { inline_keyboard = rows }
end

local function radio_list(chat_id, query)
  local stations, default_name = radio_fetch_stations()
  if not stations then return default_name end
  return radio_render(chat_id, stations, query, default_name)
end

local function smart_menu()
  local directory = plugin_directory()
  local rows = {}
  if type(jarvis.ask) == "function" then
    rows[#rows + 1] = { { text = "Моя волна", callback_data = "eco:music" }, { text = "Что играет", callback_data = "run:now" } }
    rows[#rows + 1] = { { text = "Пауза", callback_data = "eco:pause" }, { text = "Дальше", callback_data = "eco:next" } }
    rows[#rows + 1] = { { text = "Тише", callback_data = "eco:vol_down" }, { text = "Громче", callback_data = "eco:vol_up" } }
    rows[#rows + 1] = { { text = "Громкость 20%", callback_data = "eco:vol20" }, { text = "Сохрани момент", callback_data = "eco:moment" } }
  end
  if has_tool(directory, "internet-search", "internet_search") then rows[#rows + 1] = { { text = "Найди и пришли", callback_data = "eco:search" } } end
  if has_tool(directory, "todo", "todo") then rows[#rows + 1] = { { text = "Мои дела", callback_data = "eco:todo" } } end
  if has_tool(directory, "radio", "radio_rs_list_stations") then rows[#rows + 1] = { { text = "Радиостанции", callback_data = "eco:radio" } } end
  rows[#rows + 1] = { { text = "На потом", callback_data = "eco:later" }, { text = "Состояние", callback_data = "eco:health" } }
  if mute_left_seconds() > 0 then
    rows[#rows + 1] = { { text = "Включить озвучку пульта", callback_data = "eco:unmute" } }
  else
    rows[#rows + 1] = { { text = "Озвучка пульта: выкл. 30 мин", callback_data = "eco:mute30" } }
  end
  if type(jarvis.ask) == "function" then rows[#rows + 1] = { { text = "Команда (2 мин)", callback_data = "eco:modecmd" }, { text = "Режим озвучки", callback_data = "eco:modesay" } } end
  if has_tool(directory, "voice-macros", "macro_list") then
    local count = 0
    for _, item in ipairs(fetch_macro_list()) do
      if item.enabled and #item.id <= 58 then
        rows[#rows + 1] = { { text = utf8_truncate(item.name, 28), callback_data = "macro:" .. item.id } }
        count = count + 1; if count >= 8 then break end
      end
    end
  end
  rows[#rows + 1] = { { text = "Закрыть", callback_data = "action:close" } }
  return { inline_keyboard = rows }
end

extra_voice = function(raw)
  local text, low = raw_command(raw)
  if low == "сохрани момент" or low == "запомни этот трек" then
    local ready, err = configured(); if not ready then return err end
    return capture_moment(cfg.bot_token, cfg.chat_id) or "Сохранил момент и отправил в Telegram."
  end
  if low == "что мы откладывали" or low == "покажи на потом" then
    local result = send_text(notes_text(cfg.chat_id)); return result.ok and "Отправил записи в Telegram." or result.text
  end
  local prefix = "сохрани на потом "
  if low:sub(1, #prefix) == prefix then
    local ready, err = configured(); if not ready then return err end
    local item, save_err = save_note(cfg.chat_id, text:sub(#prefix + 1))
    return item and "Сохранил на потом." or save_err
  end
  local payload = nil
  for _, prefix in ipairs({ "найди в интернете ", "поищи в интернете ", "найди в сети ", "найди ", "поищи " }) do
    if low:sub(1, #prefix) == prefix then payload = text:sub(#prefix + 1); break end
  end
  if payload then
    local payload_low = lower_cyr(payload):gsub("[%p%s]+$", "")
    for _, suffix in ipairs({ " и отправь мне в телеграм", " и скинь мне в телеграм", " и пришли мне в телеграм", " и отправь в телеграм", " и скинь в телеграм", " и пришли в телеграм", " и отправь в тг", " и скинь в тг", " и пришли в тг", " и отправь в телегу", " и скинь в телегу", " и пришли мне", " и скинь мне", " и отправь мне", " и скинь", " и пришли" }) do
      if payload_low:sub(-#suffix) == suffix then return queue_search(trim(payload:sub(1, #payload_low - #suffix))) end
    end
  end
  return nil
end

local function set_remote_volume(command, token, chat_id)
  -- Громкость не повторяем автоматически и не озвучиваем ответ: уровень заранее неизвестен.
  local answer, err = ask_jarvis(command, false)
  if not answer then
    send_text_to(token, chat_id, "Не удалось получить ответ на команду громкости. Повтор автоматически не выполнялся.\n" .. tostring(err))
    return
  end
  send_text_to(token, chat_id, "Ответ Джарвиса на команду громкости:\n" .. answer .. "\n\nФактический уровень нужно проверить на колонке.")
end

local function extra_message(cmd, text, token, chat_id)
  local arg = command_text_arg(text)
  if cmd == "/find" then
    local result = search_and_send(arg, token, chat_id, true)
    if not result.ok then send_text_to(token, chat_id, result.text) end
    return true
  end
  if cmd == "/volume" then
    local value = trim(arg)
    local number = tonumber(value)
    if not number or not value:match("^%d+$") or number < 10 or number > 100 or number % 10 ~= 0 then
      send_text_to(token, chat_id, "Укажи громкость: /volume 10, /volume 20 … /volume 100 (шаг 10%). /mute отключает только озвучку пульта, а не звук колонки.")
    else
      set_remote_volume("громкость на " .. tostring(math.floor(number / 10)), token, chat_id)
    end
    return true
  end
  if cmd == "/mute" then
    local value = lower_cyr(trim(arg))
    if value == "off" or value == "0" then
      if not store_set("mute_until_ms", nil) then send_text_to(token, chat_id, "Не удалось изменить /mute: хранилище недоступно.")
      else send_text_to(token, chat_id, "Озвучка пульта снова включена.") end
      return true
    end
    if value == "status" then
      local left = mute_left_seconds()
      send_text_to(token, chat_id, left > 0 and ("Озвучка пульта выключена, осталось примерно " .. math.ceil(left / 60) .. " мин.") or "Озвучка пульта включена.")
      return true
    end
    if value == "" then value = "30" end
    local minutes, now = tonumber(value), now_ms()
    if not minutes or not value:match("^%d+$") or minutes < 1 or minutes > 1440 then send_text_to(token, chat_id, "Используй /mute 1–1440 (минуты), /mute off или /mute status.")
    elseif not now or now < 946684800000 then send_text_to(token, chat_id, "Часы колонки не синхронизированы; /mute не включён.")
    elseif not store_set("mute_until_ms", now + minutes * 60000) then send_text_to(token, chat_id, "Не удалось включить /mute: хранилище недоступно.")
    else send_text_to(token, chat_id, "Озвучка Telegram-пульта выключена на " .. minutes .. " мин. Музыка, голосовые ответы ядра и озвучка других плагинов не отключаются. /mute off — включить обратно.") end
    return true
  end
  if cmd == "/panel" then send_text_to(token, chat_id, actions_menu_text(chat_id), smart_menu()); return true end
  if cmd == "/later" then
    if arg == "" then send_text_to(token, chat_id, notes_text(chat_id))
    else local item, err = save_note(chat_id, arg); send_text_to(token, chat_id, item and ("Сохранено №" .. item.id) or err) end
    return true
  end
  if cmd == "/show" then send_text_to(token, chat_id, show_note(chat_id, arg)); return true end
  if cmd == "/forget" then send_text_to(token, chat_id, forget_note(chat_id, arg)); return true end
  if cmd == "/moment" then local err = capture_moment(token, chat_id); if err then send_text_to(token, chat_id, err) end; return true end
  if cmd == "/health" then send_text_to(token, chat_id, health_text()); return true end
  if cmd == "/state" then
    local text, markup = state_message(chat_id, true)
    send_text_to(token, chat_id, text, markup)
    return true
  end
  if cmd == "/todo" then
    local action, value = arg:match("^(%S+)%s*(.*)$")
    if arg == "" or action == "list" then
      local text, markup = todo_list_message(chat_id)
      send_text_to(token, chat_id, text, markup)
    else
      if action == "done" then action = "complete" end
      send_text_to(token, chat_id, todo_action(action, value))
    end
    return true
  end
  if cmd == "/radio" then
    if arg == "" or arg == "list" then
      local text, markup = radio_list(chat_id)
      send_text_to(token, chat_id, text, markup)
    elseif arg == "import" then
      send_text_to(token, chat_id, "Укажи URL M3U: /radio import https://raw.githubusercontent.com/…/stations.m3u")
    elseif arg:sub(1, 7) == "import " then
      local input = trim(arg:sub(8))
      local separator = input:find(" | ", 1, true)
      local url = separator and trim(input:sub(1, separator - 1)) or input
      local selected = {}
      if separator then
        for name in input:sub(separator + 3):gmatch("[^,]+") do
          name = trim(name)
          if name ~= "" then selected[#selected + 1] = name end
        end
      end
      if #selected > 30 then send_text_to(token, chat_id, "Укажи не больше 30 названий станций через запятую.")
      else send_text_to(token, chat_id, import_radio(url, token, chat_id, selected)) end
    else
      if not utf8.len(arg) or utf8.len(arg) > 120 then
        send_text_to(token, chat_id, "Название станции: до 120 символов.")
      else
        local stations, default_name = radio_fetch_stations()
        if not stations then
          send_text_to(token, chat_id, default_name)
        else
          local q = lower_cyr(trim(arg))
          local exact = nil
          for _, station in ipairs(stations) do
            if lower_cyr(station.name) == q then exact = station.name; break end
          end
          if not exact then
            for _, station in ipairs(stations) do
              for _, alias in ipairs(station.aliases) do
                if lower_cyr(alias) == q then exact = station.name; break end
              end
              if exact then break end
            end
          end
          if exact then
            run_assistant_command("включи радио " .. exact, token, chat_id, "Радио")
          else
            local text, markup = radio_render(chat_id, stations, arg, default_name)
            send_text_to(token, chat_id, text, markup)
          end
        end
      end
    end
    return true
  end
  return false
end

local function extra_callback(data, token, chat_id, cq_id, message_id)
  local todo_kind, todo_gen, todo_index = data:match("^todo:(%a+):([^:]+):(%d+)$")
  if todo_kind == "done" or todo_kind == "del" then
    todo_handle_button(todo_kind, todo_gen, todo_index, token, chat_id, cq_id, message_id)
    return true
  end
  local radio_index = data:match("^rad:(%d+)$")
  if radio_index then
    local name = radio_station_name(chat_id, tonumber(radio_index))
    if not name then
      answer_callback_query(token, cq_id, "Список устарел", true)
      send_text_to(token, chat_id, "Список станций устарел или не найден для этого чата. Открой /radio заново.")
    else
      local directory = plugin_directory()
      if not has_tool(directory, "radio", "radio_rs_list_stations") then
        answer_callback_query(token, cq_id, "Радио недоступно", true)
        send_text_to(token, chat_id, "Плагин «Радио» не запущен.")
      else
        answer_callback_query(token, cq_id, "Включаю: " .. name)
        run_assistant_command("включи радио " .. name, token, chat_id, "Радио")
      end
    end
    return true
  end
  local item_id = data:match("^later:add:(%d+)$")
  if item_id then
    answer_callback_query(token, cq_id, "Сохраняю")
    local item = last_searches[item_id]
    local now = now_ms() or 0
    if not item or item.chat ~= tostring(chat_id) or now < item.at or now - item.at > 900000 then
      send_text_to(token, chat_id, "Результат устарел или относится к другому чату. Повтори /find.")
    else
      local saved, err = save_note(chat_id, item.text, "search")
      send_text_to(token, chat_id, saved and ("Сохранено №" .. saved.id .. " в /later") or err)
    end
    return true
  end
  if data == "state:refresh" then
    answer_callback_query(token, cq_id, "Обновляю…")
    local text, markup = state_message(chat_id, true)
    if message_id ~= nil then
      if not edit_message_text(token, chat_id, message_id, text, markup) then
        send_text_to(token, chat_id, text, markup)
      end
    else
      send_text_to(token, chat_id, text, markup)
    end
    return true
  end
  if data == "state:panel" then
    answer_callback_query(token, cq_id, "Открываю")
    send_text_to(token, chat_id, actions_menu_text(chat_id), smart_menu())
    return true
  end
  if data:sub(1, 4) ~= "eco:" then return false end
  answer_callback_query(token, cq_id, "Принято")
  if data == "eco:music" then run_assistant_command("включи мою волну", token, chat_id, "Музыка")
  elseif data == "eco:vol_down" then set_remote_volume("тише на колонке", token, chat_id)
  elseif data == "eco:vol_up" then set_remote_volume("громче на колонке", token, chat_id)
  elseif data == "eco:vol20" then set_remote_volume("громкость на 2", token, chat_id)
  elseif data == "eco:pause" then run_assistant_command("пауза", token, chat_id, "Пауза")
  elseif data == "eco:next" then run_assistant_command("следующий трек", token, chat_id, "Следующий трек")
  elseif data == "eco:mute30" or data == "eco:unmute" then
    extra_message("/mute", data == "eco:mute30" and "/mute 30" or "/mute off", token, chat_id)
    if message_id ~= nil then edit_message_text(token, chat_id, message_id, actions_menu_text(chat_id), smart_menu()) end
  elseif data == "eco:modecmd" or data == "eco:modesay" then
    set_mode(data == "eco:modecmd" and MODE_CMD or MODE_SAY, chat_id)
    if message_id ~= nil then
      edit_message_text(token, chat_id, message_id, actions_menu_text(chat_id), smart_menu())
    else
      send_text_to(token, chat_id, actions_menu_text(chat_id), smart_menu())
    end
  elseif data == "eco:moment" then local err = capture_moment(token, chat_id); if err then send_text_to(token, chat_id, err) end
  elseif data == "eco:later" then send_text_to(token, chat_id, notes_text(chat_id))
  elseif data == "eco:health" then send_text_to(token, chat_id, health_text())
  elseif data == "eco:todo" then
    local text, markup = todo_list_message(chat_id)
    send_text_to(token, chat_id, text, markup)
  elseif data == "eco:radio" then
    local text, markup = radio_list(chat_id)
    send_text_to(token, chat_id, text, markup)
  elseif data == "eco:search" then send_text_to(token, chat_id, "Напиши /find тема — пришлю одну ссылку с короткой выдержкой. /search тема — до четырёх источников.")
  else send_text_to(token, chat_id, "Неизвестное действие пульта.") end
  return true
end

local function process_callback_query(token, cq)
  if type(cq) ~= "table" then return end
  if type(cq.from) == "table" and cq.from.is_bot == true then return end
  local data = trim(tostring(cq.data or ""))
  local from_id = (type(cq.from) == "table" and cq.from.id ~= nil)
    and id_text(cq.from.id) or ""
  local message = type(cq.message) == "table" and cq.message or {}
  local chat_id = (type(message.chat) == "table" and message.chat.id ~= nil)
    and id_text(message.chat.id) or from_id
  local message_id = message.message_id
  local cq_id = cq.id

  local allow = parse_allowed()
  if next(allow) == nil then
    answer_callback_query(token, cq_id, "Доступ не настроен", true)
    if chat_id ~= "" then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id .. "\nID чата: " .. chat_id
        .. "\nДоступ не настроен: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram-диспетчер YaJarvis».")
    end
    return
  end
  if from_id == "" or allow[from_id] ~= true then
    answer_callback_query(token, cq_id, "Доступ не разрешён", true)
    log_safe("callback от неразрешённого ID " .. from_id .. " проигнорирован")
    return
  end

  if extra_callback(data, token, chat_id, cq_id, message_id) then return end
  if data == "run:ping" then
    answer_callback_query(token, cq_id, "Проверяю пинг…")
    run_assistant_command("проверь пинг", token, chat_id, "Проверка пинга")
  elseif data == "run:doh" then
    answer_callback_query(token, cq_id, "Проверяю DoH…")
    run_doh_check(token, chat_id)
  elseif data == "run:now" then
    answer_callback_query(token, cq_id, "Узнаю, что играет…")
    local res = send_now_playing(token, chat_id)
    if not res.ok then
      send_text_to(token, chat_id, tostring(res.text or "Не_Shazam: не удалось узнать, что играет."))
    end
  elseif data == "mode:cmd" then
    set_mode(MODE_CMD, chat_id)
    answer_callback_query(token, cq_id, "Режим команды на 2 минуты")
    if message_id ~= nil then
      edit_message_text(token, chat_id, message_id, actions_menu_text(chat_id), actions_menu_markup())
    else
      send_text_to(token, chat_id, actions_menu_text(chat_id), actions_menu_markup())
    end
  elseif data == "mode:say" then
    set_mode(MODE_SAY, chat_id)
    answer_callback_query(token, cq_id, "Режим озвучки")
    if message_id ~= nil then
      edit_message_text(token, chat_id, message_id, actions_menu_text(chat_id), actions_menu_markup())
    else
      send_text_to(token, chat_id, actions_menu_text(chat_id), actions_menu_markup())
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
  local chat_id = id_text(msg.chat.id)
  local from_id = (type(msg.from) == "table" and msg.from.id ~= nil)
    and id_text(msg.from.id) or ""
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
        .. "\nДоступ не настроен: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram-диспетчер YaJarvis».")
    end
    return
  end
  if from_id == "" or allow[from_id] ~= true then
    if cmd == "/start" or cmd == "/help" or cmd == "/whoami" then
      send_text_to(token, chat_id,
        "Ваш Telegram ID: " .. from_id .. "\nID чата: " .. chat_id
        .. "\nДоступ не разрешён: добавьте ваш ID в настройку «Разрешённые Telegram ID» плагина «Telegram-диспетчер YaJarvis».")
    else
      log_safe("сообщение от неразрешённого ID " .. from_id .. " проигнорировано")
    end
    return
  end

  if cmd ~= nil then
    if extra_message(cmd, text, token, chat_id) then return end
    if cmd == "/start" or cmd == "/help" then
      send_text_to(token, chat_id,
        "Telegram → колонка активна.\n"
        .. "Обычный текст или голосовое сообщение — озвучивается на колонке.\n"
        .. "В режиме команды (2 мин) следующее сообщение выполняется как команда для ассистента.\n"
        .. "Команды: /panel — умный пульт, /state — живой статус, /find тема — одна ссылка, /later — заметки, /show номер — полная запись, /todo — дела, /radio — радио, /moment — сохранить трек, /volume — громкость колонки, /mute — временно выключить озвучку пульта, /health — состояние, /search тема — поиск с текстом и ссылками без ИИ, /actions — меню кнопок, /ping — проверить пинг, /doh — проверить DoH, "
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
      send_text_to(token, chat_id, actions_menu_text(chat_id), actions_menu_markup())
      return
    end
    if cmd == "/say" then
      set_mode(MODE_SAY, chat_id)
      send_text_to(token, chat_id, "🔊 Режим озвучки включён. Обычные сообщения озвучиваются на колонке.")
      return
    end
    if cmd == "/search" then
      local result = search_and_send(command_text_arg(text), token, chat_id)
      if not result.ok then send_text_to(token, chat_id, result.text) end
      return
    end
    if cmd == "/cmd" then
      local arg = command_text_arg(text)
      if arg == "" then
        set_mode(MODE_CMD, chat_id)
        send_text_to(token, chat_id,
          "🛠 Режим команды включён на 2 минуты.\nОтправьте следующее текстовое или голосовое сообщение — оно выполнится как команда для ассистента, затем режим сбросится на озвучку.")
        return
      end
      set_mode(MODE_SAY, chat_id)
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
      local res = send_now_playing(token, chat_id)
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
        .. "\nРежим: " .. mode_summary(chat_id)
        .. "\nИнтервал опроса: " .. tostring(cfg.poll_interval_s) .. " с"
        .. "\nРазрешённые ID: " .. (#ids > 0 and table.concat(ids, ", ") or "нет")
        .. "\nОзвучка пульта: " .. (mute_left_seconds() > 0 and ("выключена на ~" .. math.ceil(mute_left_seconds() / 60) .. " мин") or "включена")
        .. "\nОзвучка на колонке: " .. (type(jarvis) == "table" and type(jarvis.say) == "function" and "доступна" or "недоступна"))
      return
    end
    send_text_to(token, chat_id,
      "Неизвестная команда. Есть /panel, /state, /find, /later, /show, /todo, /radio, /moment, /volume, /mute, /health, /search, /actions, /ping, /doh, /now, /cmd, /say, /status, /help, /whoami. "
      .. "Обычный текст или голосовое сообщение озвучивается на колонке.")
    return
  end

  local mode = current_mode_mode(chat_id)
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
      set_mode(MODE_SAY, chat_id)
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
      set_mode(MODE_SAY, chat_id)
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
    backoff = math.min(POLL_BACKOFF_MAX_MS, math.max(1000, math.floor(backoff)))
    if retry_after and retry_after > 0 and retry_after < math.huge then
      backoff = math.max(backoff, math.floor(retry_after * 1000))
    end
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
  macro_cache, macro_cache_at = nil, nil
  macro_cache_fetching = false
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
  if cfg.listen_enabled then
    fetch_macro_list()
  end
  sync_bot_menu()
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
      name = "search_and_send",
      description = "Выполняет настоящий поиск через internet-search и отправляет в Telegram до четырёх источников с выдержками и ссылками. Не требует Gemini для поиска. Не вызывай повторно send для тех же результатов.",
      parameters = { type = "object", properties = { query = { type = "string", description = "Короткая тема поиска, до 250 символов" } }, required = { "query" } },
      handler = function(args)
        local query
        if type(args) == "table" then query = args.query
        elseif type(args) == "string" then query = args end
        if type(query) ~= "string" then
          return { ok = false, error = "invalid_args", text = "Нужно передать строку query с темой поиска." }
        end
        local ok, result = pcall(search_and_send, query)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось выполнить поиск и отправить результаты." }
      end,
    },
    {
      name = "send_link",
      description = "Отправляет ссылку на источник и короткое описание в Telegram. Бери URL из реального результата поиска, не придумывай адрес.",
      parameters = { type = "object", properties = {
        url = { type = "string", description = "HTTP(S)-ссылка из результата поиска" },
        text = { type = "string", description = "Короткое описание источника" },
      }, required = { "url", "text" } },
      handler = function(args)
        if type(args) ~= "table" then return { ok = false, error = "invalid_args", text = "Нужны url и text." } end
        local url = safe_http_url(args.url)
        if not url then return { ok = false, error = "invalid_url", text = "Нужна HTTP(S)-ссылка без логина, пробелов и управляющих символов." } end
        local description = plain_source(args.text, 1000)
        if description == "" then return { ok = false, error = "empty_text", text = "Добавь короткое описание ссылки." } end
        local ok, result = pcall(send_text, description .. "\n" .. url)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить ссылку." }
      end,
    },
    {
      name = "send",
      description = "Отправляет текстовое сообщение в Telegram через настроенного бота.",
      parameters = {
        type = "object",
        properties = {
          text = { type = "string", description = "Текст сообщения; длинные ответы делятся на части, до 32768 единиц UTF-16 суммарно" },
        },
        required = { "text" },
      },
      handler = function(args)
        local raw
        if type(args) == "table" then raw = args.text
        elseif type(args) == "string" then raw = args end
        if type(raw) ~= "string" then
          return { ok = false, error = "invalid_args", text = "Нужно передать строку text." }
        end
        local ok, result = pcall(function()
          return send_text(raw)
        end)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить сообщение в Telegram." }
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
        if type(args) ~= "table" or type(args.filename) ~= "string"
            or type(args.content) ~= "string" then
          return { ok = false, error = "invalid_args", text = "Не переданы параметры документа." }
        end
        local ok, result = pcall(send_document_to_tg, args.filename, args.content, args.caption)
        if ok then return result end
        return { ok = false, error = "internal_error", text = "Не удалось отправить документ в Telegram." }
      end,
    },
  },
}

return plugin
