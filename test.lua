-- Локальные тесты «Telegram + генерация картинок» с mock-рантаймом jarvis (без сети).

local cyr_upper = {
  "А","Б","В","Г","Д","Е","Ё","Ж","З","И","Й","К","Л","М","Н","О","П",
  "Р","С","Т","У","Ф","Х","Ц","Ч","Ш","Щ","Ъ","Ы","Ь","Э","Ю","Я",
}
local cyr_lower = {
  "а","б","в","г","д","е","ё","ж","з","и","й","к","л","м","н","о","п",
  "р","с","т","у","ф","х","ц","ч","ш","щ","ъ","ы","ь","э","ю","я",
}

local function lower_cyr(s)
  for i = 1, #cyr_upper do
    s = s:gsub(cyr_upper[i], cyr_lower[i])
  end
  return s
end

local function mock_norm(s)
  s = lower_cyr(tostring(s or ""))
  s = s:gsub("ё", "е")
  s = s:gsub("[%p%c]", " ")
  s = s:gsub("%s+", " ")
  s = s:gsub("^%s+", ""):gsub("%s+$", "")
  return s
end

-- Минимальный JSON для mock-рантайма.
local function json_escape(s)
  return (tostring(s):gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n")
    :gsub("\r", "\\r"):gsub("\t", "\\t"))
end

local function json_encode(v)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return v and "true" or "false" end
  if t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if math.type(v) == "integer" or v % 1 == 0 then return string.format("%d", math.floor(v)) end
    return string.format("%.17g", v)
  end
  if t == "string" then return '"' .. json_escape(v) .. '"' end
  if t == "table" then
    local count = 0
    local max_i = 0
    local all_array = true
    for k in pairs(v) do
      count = count + 1
      if type(k) == "number" and k >= 1 and k % 1 == 0 then
        if k > max_i then max_i = k end
      else
        all_array = false
      end
    end
    if count > 0 and all_array and max_i == count then
      local items = {}
      for i = 1, count do items[i] = json_encode(v[i]) end
      return "[" .. table.concat(items, ",") .. "]"
    end
    local items = {}
    for k, val in pairs(v) do
      items[#items + 1] = json_encode(tostring(k)) .. ":" .. json_encode(val)
    end
    return "{" .. table.concat(items, ",") .. "}"
  end
  error("cannot encode " .. t)
end

local function json_decode(text)
  local pos = 1
  local function skip()
    local s = text:find("[^ \t\r\n]", pos)
    if s then pos = s else pos = #text + 1 end
  end
  local parse_value
  local function parse_string()
    pos = pos + 1
    local out = {}
    while true do
      local c = text:sub(pos, pos)
      if c == "" then error("unterminated string") end
      if c == '"' then
        pos = pos + 1
        break
      end
      if c == "\\" then
        local n = text:sub(pos + 1, pos + 1)
        if n == "u" then
          local cp = tonumber(text:sub(pos + 2, pos + 5), 16) or 0
          if cp >= 0xD800 and cp <= 0xDBFF and text:sub(pos + 6, pos + 7) == "\\u" then
            local cp2 = tonumber(text:sub(pos + 8, pos + 11), 16)
            if cp2 and cp2 >= 0xDC00 and cp2 <= 0xDFFF then
              cp = 0x10000 + (cp - 0xD800) * 0x400 + (cp2 - 0xDC00)
              pos = pos + 6
            end
          end
          out[#out + 1] = utf8.char(cp)
          pos = pos + 6
        else
          local map = {
            ['"'] = '"', ["\\"] = "\\", ["/"] = "/",
            ["b"] = "\b", ["f"] = "\f", ["n"] = "\n", ["r"] = "\r", ["t"] = "\t",
          }
          out[#out + 1] = map[n] or n
          pos = pos + 2
        end
      else
        out[#out + 1] = c
        pos = pos + 1
      end
    end
    return table.concat(out)
  end
  local function parse_array_or_object(close)
    pos = pos + 1
    local result = {}
    skip()
    if text:sub(pos, pos) == close then
      pos = pos + 1
      return result
    end
    while true do
      skip()
      local key
      if close == "}" then
        key = parse_string()
        skip()
        if text:sub(pos, pos) ~= ":" then error("expected colon") end
        pos = pos + 1
      end
      local val = parse_value()
      if key ~= nil then result[key] = val else result[#result + 1] = val end
      skip()
      local d = text:sub(pos, pos)
      if d == "," then
        pos = pos + 1
      elseif d == close then
        pos = pos + 1
        break
      else
        error("expected comma or " .. close)
      end
    end
    return result
  end
  parse_value = function()
    skip()
    local c = text:sub(pos, pos)
    if c == '"' then return parse_string() end
    if c == "{" then return parse_array_or_object("}") end
    if c == "[" then return parse_array_or_object("]") end
    if text:sub(pos, pos + 3) == "true" then pos = pos + 4; return true end
    if text:sub(pos, pos + 4) == "false" then pos = pos + 5; return false end
    if text:sub(pos, pos + 3) == "null" then pos = pos + 4; return nil end
    local num = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
    if num and num ~= "" then
      pos = pos + #num
      return tonumber(num)
    end
    error("bad json at " .. tostring(pos))
  end
  local value = parse_value()
  skip()
  if pos <= #text then error("trailing json") end
  return value
end

local function mock_urlencode(s)
  local out = {}
  for i = 1, #s do
    local b = s:byte(i)
    local c = string.char(b)
    if c:match("[A-Za-z0-9%-%._~]") then
      out[#out + 1] = c
    else
      out[#out + 1] = string.format("%%%02X", b)
    end
  end
  return table.concat(out)
end

local calls = {}
local fetch_handler
local last_status = ""
local last_random = 424242
local plugin
local store_data = {}
local timers = {}
local timer_seq = 0
local logs = {}
local say_log = {}
local say_error = nil
local transcribe_calls = {}
local transcribe_handler = nil

local function default_fetch(url, opts)
  if url:find("^https://image%.pollinations%.ai/prompt/") then
    return {
      status = 200,
      ok = true,
      body_base64 = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBD",
    }
  end
  if url:find("^https://api%.telegram%.org/bot") then
    if url:find("/getUpdates", 1, true) then
      return {
        status = 200,
        ok = true,
        body = '{"ok":true,"result":[]}',
      }
    end
    return {
      status = 200,
      ok = true,
      body = '{"ok":true,"result":{"message_id":321}}',
    }
  end
  if url:find("^https://api%.telegram%.org/file/bot") then
    return {
      status = 200,
      ok = true,
      body_base64 = "T2dnUw==",
    }
  end
  error("unexpected fetch: " .. tostring(url))
end

local function add_timer(ms, fn)
  timer_seq = timer_seq + 1
  timers[#timers + 1] = { id = timer_seq, ms = ms, fn = fn }
  return timer_seq
end

local function cancel_timer(id)
  for i, t in ipairs(timers) do
    if t.id == id then
      table.remove(timers, i)
      return true
    end
  end
  return false
end

local function run_next_timer()
  local best_i = nil
  for i, t in ipairs(timers) do
    if best_i == nil or t.ms < timers[best_i].ms
        or (t.ms == timers[best_i].ms and t.id < timers[best_i].id) then
      best_i = i
    end
  end
  if best_i == nil then error("нет запланированных таймеров") end
  local t = table.remove(timers, best_i)
  t.fn()
  return t.ms
end

jarvis = {}

local function reset_env(opts)
  opts = opts or {}
  calls = {}
  fetch_handler = default_fetch
  last_status = ""
  last_random = opts.random or 424242
  store_data = {}
  if type(opts.store) == "table" then
    for k, v in pairs(opts.store) do store_data[k] = v end
  end
  timers = {}
  timer_seq = 0
  logs = {}
  say_log = {}
  say_error = opts.say_error
  transcribe_calls = {}
  transcribe_handler = opts.transcribe_handler or function()
    return { ok = true, text = "привет из голосового" }
  end
  local token = "123:SECRET_TOKEN"
  if opts.bot_token ~= nil then token = opts.bot_token end
  local chat = "12345"
  if opts.chat_id ~= nil then chat = opts.chat_id end
  local listen = opts.listen_enabled == true
  local allowed = ""
  if opts.allowed_users ~= nil then allowed = opts.allowed_users end
  local poll_interval = opts.poll_interval_s or 2
  jarvis = {
    settings = {
      bot_token = token,
      chat_id = chat,
      timeout_ms = opts.timeout_ms or 7000,
      image_size = opts.image_size or 1024,
      listen_enabled = listen,
      allowed_users = allowed,
      poll_interval_s = poll_interval,
    },
    info = { timezone = "Europe/Moscow" },
    now = function() return opts.now or 1798488000000 end,
    norm = mock_norm,
    normalize = function(s)
      local t = mock_norm(s)
      for _, wake in ipairs({ "джарвис", "jarvis", "алиса" }) do
        if t:sub(1, #wake + 1) == wake .. " " then
          t = t:sub(#wake + 2)
          break
        end
      end
      return t
    end,
    random = function(min, max)
      local v = last_random
      if v < min then v = min end
      if v > max then v = max end
      return v
    end,
    urlencode = mock_urlencode,
    json = {
      encode = json_encode,
      decode = json_decode,
    },
    status = function(s) last_status = tostring(s or "") end,
    log = function(s) logs[#logs + 1] = tostring(s or "") end,
    store = {
      get = function(key) return store_data[key] end,
      set = function(key, value)
        if value == nil then
          store_data[key] = nil
        else
          store_data[key] = value
        end
        return true
      end,
    },
    fetch = function(url, options)
      calls[#calls + 1] = { url = url, opts = options }
      return fetch_handler(url, options)
    end,
  }
  if not opts.timers_missing then
    jarvis.timers = {
      after = function(ms, fn) return add_timer(ms, fn) end,
      cancel = function(id) return cancel_timer(id) end,
    }
  end
  if not opts.say_missing then
    jarvis.say = function(text)
      if say_error then error(say_error) end
      say_log[#say_log + 1] = tostring(text or "")
    end
  end
  if not opts.transcribe_missing then
    jarvis.transcribe = function(b64, options)
      transcribe_calls[#transcribe_calls + 1] = { b64 = b64, options = options }
      return transcribe_handler(b64, options)
    end
  end
  plugin = dofile("main.lua")
  plugin.init()
end

local function assert_eq(actual, expected, label)
  if actual ~= expected then
    error(label .. ": ожидалось «" .. tostring(expected) .. "», получено «" .. tostring(actual) .. "»")
  end
end

local function assert_true(value, label)
  if value ~= true then
    error(label .. ": ожидалось true, получено " .. tostring(value))
  end
end

local function assert_false(value, label)
  if value ~= false then
    error(label .. ": ожидалось false, получено " .. tostring(value))
  end
end

local function contains(haystack, needle, label)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    error(label .. ": нет «" .. tostring(needle) .. "» в «" .. tostring(haystack) .. "»")
  end
end

local function not_contains(haystack, needle, label)
  if type(haystack) == "string" and haystack:find(needle, 1, true) then
    error(label .. ": не должно быть «" .. tostring(needle) .. "» в «" .. haystack .. "»")
  end
end

local function tool(name)
  for _, t in ipairs(plugin.tools or {}) do
    if t.name == name then return t end
  end
  error("нет инструмента " .. name)
end

local function call_tool(name, args)
  return tool(name).handler(args)
end

local function telegram_calls(method_filter)
  local out = {}
  for _, c in ipairs(calls) do
    local token, method, query = c.url:match("^https://api%.telegram%.org/bot([^/]+)/([^?]+)%??(.*)$")
    if token and (not method_filter or method == method_filter) then
      out[#out + 1] = { token = token, method = method, opts = c.opts, url = c.url, query = query or "" }
    end
  end
  return out
end

local function pollinations_calls()
  local out = {}
  for _, c in ipairs(calls) do
    if c.url:find("^https://image%.pollinations%.ai/prompt/") then
      out[#out + 1] = c
    end
  end
  return out
end

local function telegram_json_payload(call)
  assert_eq(type(call.opts.body), "string", "JSON-тело запроса")
  return json_decode(call.opts.body)
end

local function multipart_field(call, name)
  if type(call.opts.multipart) ~= "table" then error("нет multipart") end
  for _, part in ipairs(call.opts.multipart) do
    if part.name == name then return part end
  end
  return nil
end

local function ok_telegram(body, status)
  return {
    status = status or 200,
    ok = (status or 200) >= 200 and (status or 200) < 300,
    body = body or '{"ok":true,"result":{"message_id":321}}',
  }
end

local function error_telegram(status, description, extra)
  local data = { ok = false, error_code = status, description = description }
  if extra then
    for k, v in pairs(extra) do data[k] = v end
  end
  return {
    status = status,
    ok = false,
    body = json_encode(data),
  }
end

-- 1. init / configure / статус / отсутствие настроек
do
  reset_env()
  contains(last_status, "готов", "init status")

  reset_env({ bot_token = "", chat_id = "" })
  contains(last_status, "укажите токен", "статус без настроек")
  local reply = plugin.command("отправь в телеграм привет")
  contains(reply, "Не настроен Telegram", "команда без настроек")
  assert_eq(#calls, 0, "без настроек сеть не вызывается")
  local sent = call_tool("send", { text = "привет" })
  assert_false(sent.ok, "send без настроек")
  assert_eq(sent.error, "not_configured", "код ошибки send без настроек")
  local drawn = call_tool("draw_and_send", { prompt = "кот" })
  assert_false(drawn.ok, "draw без настроек")
  assert_eq(drawn.error, "not_configured", "код ошибки draw без настроек")

  reset_env()
  jarvis.settings = { bot_token = "999:OTHER", chat_id = "-100500", timeout_ms = 5000, image_size = 512 }
  plugin.configure(jarvis.settings)
  contains(last_status, "готов", "configure статус")
  local reply2 = plugin.command("скинь в телеграм проверка")
  assert_eq(reply2, "Отправил в Telegram.", "команда после configure")
  local tc = telegram_calls("sendMessage")
  assert_eq(#tc, 1, "один вызов sendMessage")
  assert_eq(tc[1].token, "999:OTHER", "токен после configure")
  local payload = telegram_json_payload(tc[1])
  assert_eq(payload.chat_id, "-100500", "chat_id после configure")
  assert_eq(tc[1].opts.timeout_ms, 5000, "timeout после configure")
  print("OK init/configure")
end

-- 2. Отправка текста голосовыми командами
do
  reset_env()
  local reply = plugin.command("отправь в телеграм купить хлеб")
  assert_eq(reply, "Отправил в Telegram.", "ответ на отправку текста")
  local tc = telegram_calls("sendMessage")
  assert_eq(#tc, 1, "один вызов sendMessage")
  assert_eq(tc[1].token, "123:SECRET_TOKEN", "токен в URL")
  assert_eq(tc[1].opts.method, "POST", "метод POST")
  assert_eq(tc[1].opts.headers["Content-Type"], "application/json", "Content-Type")
  local payload = telegram_json_payload(tc[1])
  assert_eq(payload.chat_id, "12345", "chat_id")
  assert_eq(payload.text, "купить хлеб", "текст сообщения")
  contains(last_status, "отправлено", "статус после отправки")

  reset_env()
  plugin.command("скинь в тг купить масло в гараж")
  payload = telegram_json_payload(telegram_calls("sendMessage")[1])
  assert_eq(payload.text, "купить масло в гараж", "текст через тг")

  reset_env()
  plugin.command("Джарвис, пришли в телеграм привет, как дела?")
  payload = telegram_json_payload(telegram_calls("sendMessage")[1])
  assert_eq(payload.text, "привет как дела", "нормализация текста")

  reset_env()
  local empty = plugin.command("отправь в телеграм")
  assert_eq(empty, "Назови текст, который нужно отправить в Telegram.", "пустой текст команды")
  assert_eq(#calls, 0, "пустой текст не отправляется")

  reset_env()
  local tool_res = call_tool("send", { text = "  тест из агента  " })
  assert_true(tool_res.ok, "tool send ok")
  assert_eq(tool_res.text, "Отправил в Telegram.", "tool send text")
  assert_eq(tool_res.message_id, 321, "message_id")
  payload = telegram_json_payload(telegram_calls("sendMessage")[1])
  assert_eq(payload.text, "тест из агента", "tool send обрезает пробелы")

  reset_env()
  tool_res = call_tool("send", "строка как аргумент")
  assert_true(tool_res.ok, "tool send string")
  assert_eq(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "строка как аргумент", "string arg")
  print("OK текст")
end

-- 3. Чужие команды и пустые фразы
do
  reset_env()
  assert_eq(plugin.command("расскажи анекдот"), nil, "чужая фраза")
  assert_eq(plugin.command("сколько времени"), nil, "время — не наша команда")
  assert_eq(plugin.command("отправь письмо другу"), nil, "письмо — не Telegram")
  assert_eq(plugin.command("в телеграмме пишут новости"), nil, "телеграмме — не команда")
  assert_eq(plugin.command("нарисуй"), "Что именно нарисовать?", "нарисуй без описания")
  assert_eq(plugin.command("нарисуй пожалуйста"), "Что именно нарисовать?", "нарисуй пожалуйста без описания")
  assert_eq(#calls, 0, "чужие и пустые команды не вызывают сеть")
  print("OK чужие команды")
end

-- 4. Генерация картинки: загрузка байтов и multipart
do
  reset_env({ image_size = 512, timeout_ms = 3000 })
  local reply = plugin.command("Нарисуй кота в скафандре и скинь в телеграм")
  assert_eq(reply, "Нарисовал и отправил в Telegram.", "ответ на рисование")
  local pc = pollinations_calls()
  assert_eq(#pc, 1, "один запрос к Pollinations")
  contains(pc[1].url, "https://image.pollinations.ai/prompt/", "URL Pollinations")
  contains(pc[1].url, "width=512", "ширина 512")
  contains(pc[1].url, "height=512", "высота 512")
  contains(pc[1].url, "nologo=true", "nologo")
  contains(pc[1].url, "seed=424242", "seed")
  contains(pc[1].url, "%D0%BA%D0%BE%D1%82%D0%B0", "промпт закодирован")
  not_contains(pc[1].url, "скинь", "хвост команды не попал в промпт")
  assert_eq(pc[1].opts.method, "GET", "GET Pollinations")
  assert_eq(pc[1].opts.response_encoding, "base64", "base64 ответа Pollinations")
  assert_eq(pc[1].opts.timeout_ms, 10000, "таймаут Pollinations ограничен")

  local tc = telegram_calls("sendPhoto")
  assert_eq(#tc, 1, "один вызов sendPhoto")
  assert_eq(tc[1].opts.body, nil, "multipart без body")
  local chat = multipart_field(tc[1], "chat_id")
  assert_eq(chat.value, "12345", "chat_id в multipart")
  local cap = multipart_field(tc[1], "caption")
  contains(cap.value, "Нарисовано по запросу: кота в скафандре", "подпись")
  local photo = multipart_field(tc[1], "photo")
  assert_eq(photo.filename, "photo.jpg", "имя файла JPEG")
  assert_eq(photo.content_type, "image/jpeg", "тип JPEG")
  assert_eq(photo.data_base64:sub(1, 4), "/9j/", "base64 JPEG")
  contains(last_status, "картинка отправлена", "статус после картинки")
  print("OK рисование загрузкой")
end

-- 5. Варианты фраз рисования и инструмент draw_and_send
do
  reset_env()
  plugin.command("нарисуй пожалуйста красную машину и отправь в телеграм")
  local pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("красную машину"), "очистка пожалуйста и хвоста")
  not_contains(pc[1].url, mock_urlencode("телеграм"), "телеграм не в промпте")

  reset_env()
  plugin.command("сгенерируй картинку кота в космосе")
  pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("кота в космосе"), "сгенерируй картинку")

  reset_env()
  plugin.command("сделай изображение домика в горах и скинь в тг")
  pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("домика в горах"), "сделай изображение")

  reset_env()
  plugin.command("нарисуй кота и скинь")
  pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("кота"), "хвост и скинь без телеграм")
  not_contains(pc[1].url, mock_urlencode("скинь"), "скинь не в промпте")

  reset_env()
  plugin.command("нарисуй кота в телеграм")
  pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("кота"), "хвост в телеграм")
  not_contains(pc[1].url, mock_urlencode("телеграм"), "телеграм не в промпте")
  contains(pc[1].url, "width=1024", "ширина по умолчанию")
  contains(pc[1].url, "height=1024", "высота по умолчанию")

  reset_env()
  local res = call_tool("draw_and_send", { prompt = "кот, который улыбается", caption = "Мой кот" })
  assert_true(res.ok, "tool draw_and_send ok")
  assert_eq(res.via, "upload", "via upload")
  pc = pollinations_calls()
  contains(pc[1].url, mock_urlencode("кот, который улыбается"), "промпт инструмента сохраняет запятую")
  local cap = multipart_field(telegram_calls("sendPhoto")[1], "caption")
  assert_eq(cap.value, "Мой кот", "подпись инструмента")

  reset_env()
  local empty = call_tool("draw_and_send", { prompt = "   " })
  assert_false(empty.ok, "пустой промпт инструмента")
  assert_eq(empty.error, "empty_prompt", "код пустого промпта")
  assert_eq(#calls, 0, "пустой промпт не ходит в сеть")
  print("OK варианты рисования")
end

-- 6. Fallback на прямую ссылку и ошибки Pollinations
do
  reset_env()
  fetch_handler = function(url, opts)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 402, ok = false, body_base64 = "eyJvayI6ZmFsc2V9" }
    end
    return ok_telegram()
  end
  local reply = plugin.command("нарисуй кота в скафандре и скинь в телеграм")
  assert_eq(reply, "Отправил картинку в Telegram.", "ответ fallback")
  local pc = pollinations_calls()
  assert_eq(#pc, 1, "Pollinations один раз")
  local tc = telegram_calls("sendPhoto")
  assert_eq(#tc, 1, "fallback sendPhoto")
  local payload = telegram_json_payload(tc[1])
  assert_eq(payload.photo, pc[1].url, "в Telegram ушла та же ссылка")
  contains(payload.caption, "Нарисовано по запросу: кота в скафандре", "подпись fallback")

  reset_env()
  fetch_handler = function(url, opts)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 503, ok = false, body_base64 = "eyJvayI6ZmFsc2V9" }
    end
    return ok_telegram()
  end
  local res = call_tool("draw_and_send", { prompt = "закат" })
  assert_true(res.ok, "fallback 503 ok")
  assert_eq(res.via, "url_fallback", "via fallback")
  contains(res.warning, "перегружен", "предупреждение 503")

  reset_env()
  fetch_handler = function(url, opts)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 402, ok = false, body_base64 = "eyJvayI6ZmFsc2V9" }
    end
    return error_telegram(400, "Bad Request: failed to get HTTP URL content")
  end
  res = call_tool("draw_and_send", { prompt = "кот" })
  assert_false(res.ok, "лимит и Telegram не смогли")
  contains(res.text, "лимит Pollinations", "текст лимита")
  contains(res.text, "не смог загрузить картинку", "текст ошибки Telegram")
  assert_eq(#telegram_calls("sendPhoto"), 1, "был fallback-вызов")

  reset_env()
  fetch_handler = function(url, opts)
    if url:find("image.pollinations.ai", 1, true) then
      error("timeout")
    end
    return ok_telegram()
  end
  res = call_tool("draw_and_send", { prompt = "дом" })
  assert_true(res.ok, "сетевая ошибка Pollinations + fallback")
  assert_eq(res.via, "url_fallback", "via после сетевой ошибки")
  contains(res.warning, "время ожидания", "описание таймаута")

  reset_env()
  fetch_handler = function(url, opts)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 200, ok = true, body_base64 = "eyJvayI6dHJ1ZX0=" }
    end
    return error_telegram(400, "Bad Request: wrong type of the web page content")
  end
  res = call_tool("draw_and_send", { prompt = "кот" })
  assert_false(res.ok, "не изображение")
  contains(res.text, "не изображение", "текст не изображения")
  assert_eq(#telegram_calls("sendPhoto"), 1, "после не-картинки тоже fallback")
  print("OK fallback/ошибки Pollinations")
end

-- 7. Ошибки Telegram API и network
do
  reset_env()
  fetch_handler = function() return error_telegram(401, "Unauthorized") end
  local res = call_tool("send", { text = "привет" })
  assert_false(res.ok, "401 ok=false")
  contains(res.text, "Неверный токен", "401 текст")

  reset_env()
  fetch_handler = function() return error_telegram(400, "Bad Request: chat not found") end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "Чат не найден", "chat not found")

  reset_env()
  fetch_handler = function() return error_telegram(403, "Forbidden: bot was blocked by the user") end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "заблокирован", "bot blocked")

  reset_env({ chat_id = "123" })
  res = call_tool("send", { text = "привет" })
  assert_false(res.ok, "chat_id = ID бота")
  contains(res.text, "совпадает с ID бота", "локальная проверка chat_id бота")
  assert_eq(#calls, 0, "chat_id бота не ходит в сеть")

  reset_env()
  fetch_handler = function()
    return error_telegram(403, "Forbidden: the bot can't send messages to the bot")
  end
  res = call_tool("send", { text = "привет" })
  assert_false(res.ok, "can't send messages to the bot")
  contains(res.text, "@userinfobot", "ошибка chat_id бота")

  reset_env()
  fetch_handler = function() return error_telegram(403, "Forbidden: bot can't initiate conversation with a user") end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "нажмите Start", "Start")

  reset_env()
  fetch_handler = function()
    return error_telegram(429, "Too Many Requests: retry after 12", { parameters = { retry_after = 12 } })
  end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "12", "retry_after")

  reset_env()
  fetch_handler = function() return error_telegram(400, "Bad Request: message is too long") end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "4096", "too long")

  reset_env()
  fetch_handler = function() return error_telegram(500, "") end
  res = call_tool("send", { text = "привет" })
  contains(res.text, "HTTP 500", "HTTP 500")

  reset_env()
  fetch_handler = function(url)
    error("POST " .. url .. " failed: timeout\nstack traceback:\n\t[C]: in ?\n\t[C]: in function 'pcall'")
  end
  res = call_tool("send", { text = "привет" })
  assert_false(res.ok, "network error")
  contains(res.text, "Telegram не ответил", "network error текст")
  contains(res.text, "время ожидания", "network error timeout")
  contains(res.text, "Включите VPN", "подсказка про VPN")
  not_contains(res.text, "SECRET_TOKEN", "токен не утекает в timeout")
  not_contains(res.text, "stack traceback", "traceback не попадает в ответ")
  not_contains(res.text, "[C]:", "стек не попадает в ответ")

  reset_env()
  fetch_handler = function(url)
    error("boom " .. url .. "\nstack traceback:\n\t[C]: in ?")
  end
  res = call_tool("send", { text = "привет" })
  assert_false(res.ok, "network error boom")
  contains(res.text, "Telegram API", "network error boom текст")
  not_contains(res.text, "SECRET_TOKEN", "токен не утекает")
  contains(res.text, "/bot***", "токен замаскирован")
  not_contains(res.text, "stack traceback", "traceback не утекает")
  not_contains(res.text, "[C]:", "стек не утекает")

  reset_env()
  fetch_handler = function() return error_telegram(400, "Bad Request: wrong HTTP URL specified") end
  res = call_tool("send_photo", { url = "https://example.com/a.jpg" })
  assert_false(res.ok, "wrong URL")
  contains(res.text, "не смог загрузить картинку", "wrong URL текст")
  print("OK ошибки Telegram")
end

-- 8. Инструменты send_photo и валидация
do
  reset_env()
  local url = "https://example.com/cat.jpg?x=1&y=2"
  local long_caption = string.rep("я", 1500)
  local res = call_tool("send_photo", { url = url, caption = long_caption })
  assert_true(res.ok, "send_photo ok")
  assert_eq(res.text, "Картинку отправил.", "send_photo текст")
  assert_eq(res.message_id, 321, "send_photo message_id")
  local tc = telegram_calls("sendPhoto")
  assert_eq(#tc, 1, "send_photo вызов")
  local payload = telegram_json_payload(tc[1])
  assert_eq(payload.photo, url, "photo url")
  assert_eq(utf8.len(payload.caption), 1024, "подпись обрезана до 1024 символов")
  assert_eq(payload.chat_id, "12345", "chat_id send_photo")

  reset_env()
  res = call_tool("send_photo", { url = "" })
  assert_false(res.ok, "пустой url")
  assert_eq(res.error, "invalid_url", "пустой url код")
  res = call_tool("send_photo", { url = "ftp://example.com/a.jpg" })
  assert_false(res.ok, "ftp url")
  assert_eq(res.error, "invalid_url", "ftp код")
  res = call_tool("send_photo", { url = "https://user:pass@example.com/a.jpg" })
  assert_false(res.ok, "url с логином")
  res = call_tool("send_photo", { url = "https://example.com/a b.jpg" })
  assert_false(res.ok, "url с пробелом")
  assert_eq(#calls, 0, "невалидные url не ходят в сеть")

  reset_env()
  res = call_tool("send", { text = string.rep("а", 4097) })
  assert_false(res.ok, "слишком длинный текст")
  assert_eq(res.error, "too_long", "too_long код")
  assert_eq(#calls, 0, "длинный текст не отправляется")
  res = call_tool("send", { text = "   " })
  assert_false(res.ok, "пустой текст")
  assert_eq(res.error, "empty_text", "empty_text код")
  print("OK send_photo/валидация")
end

-- 9. Настройки: таймаут и размер
do
  reset_env({ timeout_ms = 1000, image_size = 2048 })
  plugin.command("скинь в телеграм тест")
  assert_eq(telegram_calls("sendMessage")[1].opts.timeout_ms, 7000, "некорректный таймаут -> default")
  plugin.command("нарисуй кота")
  local pc = pollinations_calls()
  contains(pc[1].url, "width=1024", "некорректный размер -> default")
  contains(pc[1].url, "height=1024", "некорректный размер -> default height")

  reset_env()
  plugin.configure({ timeout_ms = 15000, image_size = 256 })
  plugin.command("скинь в телеграм тест")
  assert_eq(telegram_calls("sendMessage")[1].opts.timeout_ms, 15000, "таймаут 15000")
  plugin.command("нарисуй кота")
  pc = pollinations_calls()
  contains(pc[1].url, "width=256", "размер 256")
  assert_eq(pc[1].opts.timeout_ms, 3000, "таймаут Pollinations при 15000 = 3000")

  reset_env({ timeout_ms = 2000, image_size = 1536 })
  plugin.command("нарисуй кота")
  pc = pollinations_calls()
  contains(pc[1].url, "width=1536", "размер 1536")
  assert_eq(pc[1].opts.timeout_ms, 10000, "таймаут Pollinations при 2000 = 10000")
  print("OK настройки")
end

-- 10. PNG/WebP/GIF магические байты
do
  reset_env()
  fetch_handler = function(url)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 200, ok = true, body_base64 = "iVBORw0KGgoAAAANSUhEUg" }
    end
    return ok_telegram()
  end
  local res = call_tool("draw_and_send", { prompt = "пейзаж" })
  assert_true(res.ok, "PNG ok")
  local photo = multipart_field(telegram_calls("sendPhoto")[1], "photo")
  assert_eq(photo.filename, "photo.png", "PNG filename")
  assert_eq(photo.content_type, "image/png", "PNG type")

  reset_env()
  fetch_handler = function(url)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 200, ok = true, body_base64 = "UklGRh4AAABXRUJQVlA4T" }
    end
    return ok_telegram()
  end
  res = call_tool("draw_and_send", { prompt = "лес" })
  assert_true(res.ok, "WebP ok")
  photo = multipart_field(telegram_calls("sendPhoto")[1], "photo")
  assert_eq(photo.filename, "photo.webp", "WebP filename")
  assert_eq(photo.content_type, "image/webp", "WebP type")

  reset_env()
  fetch_handler = function(url)
    if url:find("image.pollinations.ai", 1, true) then
      return { status = 200, ok = true, body_base64 = "R0lGODlhAQABAIAAAAAAAP///yw" }
    end
    return ok_telegram()
  end
  res = call_tool("draw_and_send", { prompt = "гифка" })
  assert_true(res.ok, "GIF ok")
  photo = multipart_field(telegram_calls("sendPhoto")[1], "photo")
  assert_eq(photo.filename, "photo.gif", "GIF filename")
  assert_eq(photo.content_type, "image/gif", "GIF type")
  print("OK типы изображений")
end

-- 11. Прослушивание: выключено по умолчанию, включение планирует опрос
do
  reset_env()
  assert_eq(#timers, 0, "без listen_enabled таймеров нет")
  contains(last_status, "готов", "статус без прослушивания")

  reset_env({ listen_enabled = true })
  assert_eq(#timers, 1, "listen_enabled планирует таймер опроса")
  assert_eq(timers[1].ms, 150, "первый опрос через 150 мс")
  contains(last_status, "слушаю", "статус слушаю")

  reset_env({ listen_enabled = true })
  plugin.configure({ listen_enabled = false })
  assert_eq(#timers, 0, "выключение прослушивания снимает таймер")
  contains(last_status, "готов", "статус после выключения")
  print("OK polling: init/configure")
end

-- 12. Опрос getUpdates: offset, обработка текста и озвучка
do
  local function message_update(update_id, msg, date)
    return {
      update_id = update_id,
      message = {
        message_id = update_id + 100,
        date = date or 1798488000,
        chat = { id = 12345 },
        from = { id = 12345 },
        text = msg,
      },
    }
  end

  reset_env({
    listen_enabled = true,
    allowed_users = "12345",
    poll_interval_s = 3,
    store = { offset = 101 },
  })
  local updates_body
  fetch_handler = function(url, opts)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = updates_body }
    end
    if url:find("/sendMessage", 1, true) then
      return ok_telegram()
    end
    error("unexpected fetch: " .. url)
  end
  updates_body = json_encode({
    ok = true,
    result = {
      message_update(100, "старое сообщение"),
      message_update(101, "привет колонке"),
      message_update(102, "второе сообщение"),
      { update_id = 101, message = message_update(101, "дубль").message },
    },
  })
  run_next_timer()
  local gu = telegram_calls("getUpdates")
  assert_eq(#gu, 1, "один запрос getUpdates")
  assert_eq(gu[1].opts.method, "GET", "getUpdates GET")
  contains(gu[1].url, "limit=10", "limit=10")
  contains(gu[1].url, "timeout=0", "timeout=0")
  contains(gu[1].url, "offset=101", "offset из store")
  assert_eq(store_data.offset, 103, "offset сохранён после обработки")
  assert_eq(#say_log, 2, "озвучены только новые сообщения без дубля")
  assert_eq(say_log[1], "привет колонке", "текст 1")
  assert_eq(say_log[2], "второе сообщение", "текст 2")
  local sm = telegram_calls("sendMessage")
  assert_eq(#sm, 2, "два подтверждения в Telegram")
  local conf = telegram_json_payload(sm[1])
  assert_eq(conf.chat_id, "12345", "подтверждение в чат источника")
  contains(conf.text, "Озвучил на колонке", "текст подтверждения")
  contains(conf.text, "привет колонке", "подтверждение содержит текст")
  assert_eq(#timers, 1, "следующий опрос запланирован")
  assert_eq(timers[1].ms, 150, "при наличии обновлений опрос через 150 мс до опустошения")
  print("OK polling: offset и текст")
end

-- 13. Авторизация, /start, /whoami, /status и fallback на chat_id
do
  local function run_updates(updates)
    fetch_handler = function(url, opts)
      if url:find("/getUpdates", 1, true) then
        return { status = 200, ok = true, body = json_encode({ ok = true, result = updates }) }
      end
      if url:find("/sendMessage", 1, true) then
        return ok_telegram()
      end
      error("unexpected fetch: " .. url)
    end
    run_next_timer()
  end

  reset_env({ listen_enabled = true, allowed_users = "777, -100500" })
  run_updates({
    { update_id = 1, message = { message_id = 1, date = 1798488000, chat = { id = 777 }, from = { id = 777 }, text = "алиса привет" } },
    { update_id = 2, message = { message_id = 2, date = 1798488000, chat = { id = 888 }, from = { id = 888 }, text = "чужой текст" } },
    { update_id = 3, message = { message_id = 3, date = 1798488000, chat = { id = 888 }, from = { id = 888 }, text = "/start" } },
    { update_id = 4, message = { message_id = 4, date = 1798488000, chat = { id = 888 }, from = { id = 888 }, text = "/whoami" } },
    { update_id = 5, message = { message_id = 5, date = 1798488000, chat = { id = -100500 }, from = { id = 999 }, text = "из группы" } },
  })
  assert_eq(#say_log, 2, "озвучены только разрешённые")
  assert_eq(say_log[1], "алиса привет", "разрешённый пользователь")
  assert_eq(say_log[2], "из группы", "разрешённый чат")
  local sm = telegram_calls("sendMessage")
  assert_eq(#sm, 4, "2 подтверждения + ответы /start и /whoami")
  local texts = {}
  for _, c in ipairs(sm) do texts[#texts + 1] = telegram_json_payload(c).text end
  local joined = table.concat(texts, "\n---\n")
  contains(joined, "Ваш Telegram ID: 888", "неразрешённому /start сообщает ID")
  contains(joined, "ID чата: 888", "ID чата в ответе")
  contains(joined, "Ваш Telegram ID: 888", "неразрешённому /whoami сообщает ID")
  assert_true(#logs >= 1, "неразрешённое сообщение залогировано")
  assert_true(joined:find("чужой текст", 1, true) == nil, "чужой текст не озвучен и не подтверждён")

  -- chat_id используется как разрешённый ID, если allowed_users пуст
  reset_env({ listen_enabled = true, chat_id = "12345", allowed_users = "" })
  run_updates({
    { update_id = 6, message = { message_id = 6, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, text = "через chat_id" } },
  })
  assert_eq(#say_log, 1, "chat_id из настроек разрешает доступ")
  assert_eq(say_log[1], "через chat_id", "текст из chat_id")

  -- Без allowed_users и chat_id доступ не настроен: ответ с ID, без озвучки
  reset_env({ listen_enabled = true, chat_id = "", allowed_users = "" })
  run_updates({
    { update_id = 7, message = { message_id = 7, date = 1798488000, chat = { id = 555 }, from = { id = 555 }, text = "привет" } },
  })
  assert_eq(#say_log, 0, "без настроенного доступа не озвучивает")
  local no_access = telegram_calls("sendMessage")
  assert_eq(#no_access, 1, "ответ без доступа")
  contains(telegram_json_payload(no_access[1]).text, "Доступ не настроен", "подсказка настроить доступ")
  print("OK polling: auth/start/whoami")
end

-- 14. Команды бота: /help, /whoami, /status, неизвестная и боты игнорируются
do
  local function send_one(text, from_id, chat_id, extra)
    reset_env({ listen_enabled = true, allowed_users = "777" })
    local msg = {
      message_id = 1,
      date = 1798488000,
      chat = { id = chat_id or 777 },
      from = { id = from_id or 777 },
      text = text,
    }
    if extra then for k, v in pairs(extra) do msg[k] = v end end
    fetch_handler = function(url, opts)
      if url:find("/getUpdates", 1, true) then
        return { status = 200, ok = true, body = json_encode({ ok = true, result = {
          { update_id = 10, message = msg },
        } }) }
      end
      if url:find("/sendMessage", 1, true) then return ok_telegram() end
      error("unexpected fetch: " .. url)
    end
    run_next_timer()
    local sm = telegram_calls("sendMessage")
    if #sm == 0 then return nil end
    return telegram_json_payload(sm[1]).text
  end

  contains(send_one("/help"), "Команды", "/help")
  contains(send_one("/start"), "Telegram → колонка активна", "/start")
  contains(send_one("/whoami"), "Ваш Telegram ID: 777", "/whoami")
  local st = send_one("/status")
  contains(st, "Прослушивание: включено", "/status listen")
  contains(st, "Интервал опроса: 2 с", "/status interval")
  contains(st, "Разрешённые ID: 777", "/status ids")
  contains(st, "Озвучка на колонке: доступна", "/status say")
  contains(send_one("/unknown"), "Неизвестная команда", "неизвестная команда")
  assert_eq(#say_log, 0, "команды не озвучиваются")
  assert_eq(send_one("привет", 555, 555), nil, "неразрешённый текст не получает ответа")

  -- сообщения от ботов игнорируются
  reset_env({ listen_enabled = true, allowed_users = "777" })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 11, message = {
          message_id = 2, date = 1798488000,
          chat = { id = 777 }, from = { id = 777, is_bot = true }, text = "сообщение бота",
        } },
      } }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#say_log, 0, "сообщение бота не озвучено")
  assert_eq(#telegram_calls("sendMessage"), 0, "боту не отвечаем")
  print("OK polling: команды")
end

-- 15. Голосовые сообщения: скачивание, транскрибация, озвучка
do
  local function voice_update(update_id, media, extra)
    local msg = {
      message_id = update_id,
      date = 1798488000,
      chat = { id = 12345 },
      from = { id = 12345 },
      voice = media,
    }
    if extra then for k, v in pairs(extra) do msg[k] = v end end
    return { update_id = update_id, message = msg }
  end

  reset_env({ listen_enabled = true, allowed_users = "12345" })
  fetch_handler = function(url, opts)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        voice_update(20, { file_id = "voice_file_1", file_size = 1000, mime_type = "audio/ogg" }),
      } }) }
    end
    if url:find("/getFile", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = { file_id = "voice_file_1", file_path = "voice/file_1.oga" } }) }
    end
    if url:find("/file/bot", 1, true) then
      return { status = 200, ok = true, body_base64 = "T2dnUw==" }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  local gf = telegram_calls("getFile")
  assert_eq(#gf, 1, "вызов getFile")
  contains(gf[1].url, "file_id=voice_file_1", "file_id в getFile")
  local dl = nil
  for _, c in ipairs(calls) do
    if c.url:find("/file/bot", 1, true) then dl = c end
  end
  assert_true(dl ~= nil, "скачивание файла voice")
  assert_eq(dl.url, "https://api.telegram.org/file/bot123:SECRET_TOKEN/voice/file_1.oga", "URL скачивания")
  assert_eq(dl.opts.response_encoding, "base64", "base64 при скачивании")
  assert_eq(dl.opts.timeout_ms, 20000, "таймаут скачивания")
  assert_eq(#transcribe_calls, 1, "вызов transcribe")
  assert_eq(transcribe_calls[1].b64, "T2dnUw==", "base64 передан в transcribe")
  assert_eq(transcribe_calls[1].options.format, "ogg", "формат ogg для .oga")
  assert_eq(#say_log, 1, "голосовое озвучено")
  assert_eq(say_log[1], "привет из голосового", "распознанный текст")
  local sm = telegram_calls("sendMessage")
  assert_eq(#sm, 1, "подтверждение голосового")
  local conf = telegram_json_payload(sm[1]).text
  contains(conf, "🎙", "иконка голосового")
  contains(conf, "привет из голосового", "текст в подтверждении")
  contains(conf, "Озвучил на колонке", "подтверждение озвучки")

  -- подпись к голосовому добавляется перед текстом
  reset_env({ listen_enabled = true, allowed_users = "12345" })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        voice_update(21, { file_id = "v2", file_size = 500 }, { caption = "Важное" }),
      } }) }
    end
    if url:find("/getFile", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = { file_id = "v2", file_path = "voice/v2.mp3" } }) }
    end
    if url:find("/file/bot", 1, true) then
      return { status = 200, ok = true, body_base64 = "SUQz" }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(transcribe_calls[1].options.format, "mp3", "формат mp3")
  assert_eq(say_log[1], "Важное: привет из голосового", "подпись перед распознанным текстом")

  -- слишком большое голосовое не скачивается
  reset_env({ listen_enabled = true, allowed_users = "12345" })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        voice_update(22, { file_id = "big", file_size = 3 * 1024 * 1024 }),
      } }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#telegram_calls("getFile"), 0, "большой файл не запрашивается")
  assert_eq(#say_log, 0, "большой файл не озвучен")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "слишком большое", "ошибка размера")
  print("OK polling: голосовые")
end

-- 16. Ошибки транскрибации/озвучки и отсутствие runtime-функций
do
  reset_env({ listen_enabled = true, allowed_users = "12345", transcribe_missing = true })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 30, message = { message_id = 30, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, voice = { file_id = "v", file_size = 10 } } },
      } }) }
    end
    if url:find("/getFile", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = { file_id = "v", file_path = "voice/v.ogg" } }) }
    end
    if url:find("/file/bot", 1, true) then
      return { status = 200, ok = true, body_base64 = "T2dnUw==" }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#say_log, 0, "без transcribe не озвучено")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "Распознавание речи недоступно", "ошибка transcribe missing")

  reset_env({ listen_enabled = true, allowed_users = "12345", transcribe_handler = function()
    return { ok = false, error = "STT offline" }
  end })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 31, message = { message_id = 31, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, voice = { file_id = "v", file_size = 10 } } },
      } }) }
    end
    if url:find("/getFile", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = { file_id = "v", file_path = "voice/v.ogg" } }) }
    end
    if url:find("/file/bot", 1, true) then
      return { status = 200, ok = true, body_base64 = "T2dnUw==" }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "STT offline", "ошибка transcribe")

  reset_env({ listen_enabled = true, allowed_users = "12345", say_missing = true })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 32, message = { message_id = 32, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, text = "привет" } },
      } }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#say_log, 0, "без say не озвучено")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "Не удалось озвучить", "ошибка say missing")

  reset_env({ listen_enabled = true, allowed_users = "12345", say_error = "speaker busy" })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 33, message = { message_id = 33, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, text = "привет" } },
      } }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#say_log, 0, "ошибка say не озвучивает")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "speaker busy", "текст ошибки say")

  -- длинный текст обрезается до 600 символов для say
  reset_env({ listen_enabled = true, allowed_users = "12345" })
  local long_text = string.rep("а", 700)
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = json_encode({ ok = true, result = {
        { update_id = 34, message = { message_id = 34, date = 1798488000, chat = { id = 12345 }, from = { id = 12345 }, text = long_text } },
      } }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(utf8.len(say_log[1]), 600, "say обрезан до 600 символов")
  print("OK polling: ошибки runtime")
end

-- 17. Ошибки/бэкофф getUpdates: 401, 409, 429, сеть
do
  local function run_poll_error(status, description, extra)
    fetch_handler = function(url)
      if url:find("/getUpdates", 1, true) then
        return error_telegram(status, description, extra)
      end
      error("unexpected fetch: " .. url)
    end
    run_next_timer()
  end

  reset_env({ listen_enabled = true })
  run_poll_error(401, "Unauthorized")
  contains(last_status, "неверный токен", "401 статус")
  assert_eq(#timers, 1, "после 401 запланирован повтор")
  assert_eq(timers[1].ms, 2000, "бэкофф 2 с")

  reset_env({ listen_enabled = true })
  run_poll_error(409, "Conflict: terminated by other getUpdates request")
  contains(last_status, "конфликт 409", "409 статус")
  assert_eq(timers[1].ms, 2000, "409 бэкофф")

  reset_env({ listen_enabled = true })
  run_poll_error(429, "Too Many Requests", { parameters = { retry_after = 12 } })
  contains(last_status, "лимит запросов", "429 статус")
  assert_eq(timers[1].ms, 12000, "retry_after 12 с")

  reset_env({ listen_enabled = true })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then error("timeout") end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  contains(last_status, "нет связи", "сетевое сообщение статуса")
  assert_eq(timers[1].ms, 2000, "сетевой бэкофф 2 с")
  run_next_timer()
  assert_eq(timers[1].ms, 4000, "второй бэкофф 4 с")
  assert_true(#logs >= 1, "ошибка залогирована")

  -- восстановление связи сбрасывает fail_streak
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      return { status = 200, ok = true, body = '{"ok":true,"result":[]}' }
    end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  contains(last_status, "слушаю", "связь восстановлена")
  assert_eq(timers[1].ms, 2000, "обычный интервал опроса 2 с")
  print("OK polling: ошибки и бэкофф")
end

-- 18. Отсутствие таймеров и первый запуск: пропуск старых сообщений
do
  reset_env({ listen_enabled = true, timers_missing = true })
  contains(last_status, "нужны таймеры", "нет timers -> подсказка")
  assert_eq(#calls, 0, "без таймеров опрос не идёт")

  local old = 1798488000 - 1000
  local fresh = 1798488000
  reset_env({ listen_enabled = true, allowed_users = "12345" })
  fetch_handler = function(url)
    if url:find("/getUpdates", 1, true) then
      local result = {}
      for i = 1, 5 do
        result[#result + 1] = {
          update_id = 50 + i,
          message = { message_id = 50 + i, date = old, chat = { id = 12345 }, from = { id = 12345 }, text = "старое " .. i },
        }
      end
      result[5].message.date = fresh
      result[5].message.text = "свежее"
      result[4].message.date = fresh
      result[4].message.text = "свежее 2"
      result[3].message.date = fresh
      result[3].message.text = "свежее 3"
      return { status = 200, ok = true, body = json_encode({ ok = true, result = result }) }
    end
    if url:find("/sendMessage", 1, true) then return ok_telegram() end
    error("unexpected fetch: " .. url)
  end
  run_next_timer()
  assert_eq(#say_log, 3, "на первом запуске старые сообщения пропущены, последние 3 свежие озвучены")
  assert_eq(say_log[1], "свежее 3", "первое из последних трёх")
  assert_eq(say_log[2], "свежее 2", "второе из последних трёх")
  assert_eq(say_log[3], "свежее", "свежее сообщение обработано")
  assert_eq(store_data.offset, 56, "offset ушёл за все пропущенные")
  print("OK polling: timers/первый запуск")
end

print("ALL TG-SENDER TESTS PASSED")
