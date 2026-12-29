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
local now_value = 1798488000000
local ask_log = {}
local ask_handler = nil
local plugins_calls = {}
local plugins_handler = nil

local function default_plugins_handler(plugin_id, tool_name, args, opts)
  if plugin_id == "voice-macros" and tool_name == "macro_list" then
    return {
      ok = true,
      result = {
        ok = true,
        text = "Доброе утро (morning); Проверка сети (netcheck)",
        macro_list = {
          { id = "morning", name = "Доброе утро", enabled = true, builtin = true, steps_count = 2 },
          { id = "netcheck", name = "Проверка сети", enabled = true, builtin = true, steps_count = 2 },
          { id = "disabled_one", name = "Выключен", enabled = false, builtin = true, steps_count = 1 },
        },
        macros = { { id = "morning", name = "Доброе утро" } },
      },
    }
  end
  if plugin_id == "voice-macros" and tool_name == "macro_run" then
    local name = type(args) == "table" and tostring(args.name or args.id or "") or ""
    return {
      ok = true,
      result = {
        ok = true,
        macro = name,
        speech = "Макрос " .. name .. " выполнен.",
        text = "Макрос " .. name .. " выполнен.",
      },
    }
  end
  if plugin_id == "doh-checker" and tool_name == "dns_check_ai" then
    return {
      ok = true,
      result = {
        ok = true,
        best = "dns.comss.one",
        active = "dns.comss.one",
        working_count = 1,
        total = 2,
        results = {
          { host = "dns.comss.one", ok = true, all_ok = true, ok_count = 4, total_domains = 4, ms = 120 },
          { host = "dns.dns-ai.ru", ok = false, error = "timeout" },
        },
      },
    }
  end
  return { ok = false, error = "нет инструмента " .. tostring(plugin_id) .. "." .. tostring(tool_name), code = "not_found" }
end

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
  now_value = opts.now or 1798488000000
  ask_log = {}
  ask_handler = opts.ask_handler or function(text, options)
    return { ok = true, answer = "ответ на: " .. tostring(text) }
  end
  plugins_calls = {}
  plugins_handler = opts.plugins_handler or default_plugins_handler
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
    now = function() return now_value end,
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
  if not opts.ask_missing then
    jarvis.ask = function(text, options)
      ask_log[#ask_log + 1] = { text = text, options = options }
      return ask_handler(text, options)
    end
  end
  if not opts.plugins_missing then
    jarvis.plugins = {
      list = function() return {} end,
      call = function(plugin_id, tool_name, args, opts)
        plugins_calls[#plugins_calls + 1] = {
          plugin_id = plugin_id, tool = tool_name, args = args, opts = opts,
        }
        return plugins_handler(plugin_id, tool_name, args, opts)
      end,
    }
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

-- 20. Inline-кнопки: callback_query, авторизация и действия
do
  local function run_updates(updates)
    fetch_handler = function(url, opts)
      if url:find("/getUpdates", 1, true) then
        return { status = 200, ok = true, body = json_encode({ ok = true, result = updates }) }
      end
      if url:find("^https://api%.telegram%.org/bot") then
        return ok_telegram()
      end
      error("unexpected fetch: " .. tostring(url))
    end
    run_next_timer()
  end

  local function callback_update(update_id, data, from_id, chat_id)
    local uid = from_id or 777
    return {
      update_id = update_id,
      callback_query = {
        id = "cb" .. tostring(update_id),
        from = { id = uid },
        data = data,
        message = {
          message_id = 500 + update_id,
          date = 1798488000,
          chat = { id = chat_id or uid },
        },
      },
    }
  end

  local function answer_payloads()
    local out = {}
    for _, c in ipairs(telegram_calls("answerCallbackQuery")) do
      out[#out + 1] = telegram_json_payload(c)
    end
    return out
  end

  -- run:ping через кнопку
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(200, "run:ping") })
  local answers = answer_payloads()
  assert_eq(#answers, 1, "answerCallbackQuery вызван один раз")
  assert_eq(answers[1].callback_query_id, "cb200", "callback_query_id")
  contains(answers[1].text, "Проверяю пинг", "текст ответа на кнопку")
  assert_eq(#ask_log, 1, "кнопка пинга вызывает ask")
  assert_eq(ask_log[1].text, "проверь пинг", "текст пинга из кнопки")
  assert_eq(#say_log, 1, "кнопка пинга озвучивает ответ")

  -- run:doh
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(201, "run:doh") })
  assert_eq(#answer_payloads(), 1, "ответ на кнопку DoH")
  assert_eq(plugins_calls[1].plugin_id, "doh-checker", "кнопка DoH -> doh-checker")
  contains(telegram_json_payload(telegram_calls("sendMessage")[#telegram_calls("sendMessage")]).text,
    "Лучший под ИИ", "отчёт DoH из кнопки")

  -- mode:cmd: кнопка включает режим и правит сообщение меню
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(202, "mode:cmd") })
  assert_eq(store_data.mode, "cmd", "кнопка включает режим команды")
  assert_eq(store_data.mode_until, 1798488000000 + 120000, "кнопка ставит 2 минуты")
  assert_eq(#answer_payloads(), 1, "ответ на кнопку режима")
  local edits = telegram_calls("editMessageText")
  assert_eq(#edits, 1, "меню отредактировано")
  local edit_payload = telegram_json_payload(edits[1])
  assert_eq(edit_payload.message_id, 702, "edit message_id")
  contains(edit_payload.text, "Режим: команда", "меню показывает режим команды")
  assert_true(type(edit_payload.reply_markup) == "table", "меню сохраняет кнопки")

  -- mode:say: сбрасывает режим
  run_updates({ callback_update(203, "mode:say") })
  assert_eq(store_data.mode, nil, "кнопка режима озвучки сбрасывает cmd")
  assert_eq(#telegram_calls("editMessageText"), 2, "меню отредактировано повторно")

  -- macro:<id>
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(204, "macro:morning") })
  assert_eq(#answer_payloads(), 1, "ответ на кнопку макроса")
  local run_call = nil
  for _, c in ipairs(plugins_calls) do
    if c.tool == "macro_run" then run_call = c break end
  end
  assert_true(run_call ~= nil, "кнопка макроса вызывает macro_run")
  assert_eq(run_call.plugin_id, "voice-macros", "макрос запускает voice-macros")
  assert_eq(run_call.args.name, "morning", "id макроса передан")
  local macro_msg = telegram_json_payload(telegram_calls("sendMessage")[#telegram_calls("sendMessage")]).text
  contains(macro_msg, "Макрос «morning» выполнен", "подтверждение макроса")
  assert_eq(#say_log, 0, "озвучку макроса делает voice-macros, дубля нет")

  -- macro_run без speech: озвучиваем итог сами
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    plugins_handler = function(plugin_id, tool_name)
      if tool_name == "macro_run" then
        return { ok = true, result = { ok = true, macro = "night", speech = "", text = "Спокойной ночи" } }
      end
      return default_plugins_handler(plugin_id, tool_name)
    end,
  })
  run_updates({ callback_update(205, "macro:night") })
  assert_eq(#say_log, 1, "пустой speech озвучивается из text")
  assert_eq(say_log[1], "Спокойной ночи", "текст fallback-озвучки")

  -- ошибка макроса
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    plugins_handler = function(plugin_id, tool_name)
      if tool_name == "macro_run" then
        return { ok = false, error = "Макрос не найден", code = "invalid" }
      end
      return default_plugins_handler(plugin_id, tool_name)
    end,
  })
  run_updates({ callback_update(206, "macro:ghost") })
  contains(telegram_json_payload(telegram_calls("sendMessage")[#telegram_calls("sendMessage")]).text,
    "Не удалось выполнить макрос", "ошибка макроса в чат")

  -- action:close удаляет меню
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(207, "action:close") })
  local dels = telegram_calls("deleteMessage")
  assert_eq(#dels, 1, "кнопка закрытия удаляет сообщение")
  assert_eq(telegram_json_payload(dels[1]).message_id, 707, "delete message_id")
  assert_eq(#telegram_calls("sendMessage"), 0, "закрытие ничего не пишет в чат")

  -- неизвестное действие
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(208, "what:ever") })
  contains(answer_payloads()[1].text, "Неизвестное действие", "неизвестная кнопка")

  -- неразрешённый пользователь: alert без действий
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(209, "run:ping", 888, 888) })
  answers = answer_payloads()
  assert_eq(#answers, 1, "неразрешённому отвечаем alert")
  assert_eq(answers[1].show_alert, true, "alert для неразрешённого")
  contains(answers[1].text, "Доступ не разрешён", "текст отказа")
  assert_eq(#ask_log, 0, "неразрешённый callback не выполняется")
  assert_eq(#telegram_calls("sendMessage"), 0, "неразрешённому не пишем в чат")

  -- callback от бота игнорируется
  reset_env({ listen_enabled = true, allowed_users = "777" })
  local bot_cb = callback_update(210, "run:ping")
  bot_cb.callback_query.from.is_bot = true
  run_updates({ bot_cb })
  assert_eq(#answer_payloads(), 0, "callback бота игнорируется")
  assert_eq(#ask_log, 0, "callback бота не выполняется")

  -- без настроенного доступа: alert + подсказка с ID
  reset_env({ listen_enabled = true, chat_id = "", allowed_users = "" })
  run_updates({ callback_update(211, "run:ping", 555, 555) })
  answers = answer_payloads()
  assert_eq(#answers, 1, "без доступа отвечаем alert")
  contains(answers[1].text, "Доступ не настроен", "текст про доступ")
  local no_access = telegram_calls("sendMessage")
  assert_eq(#no_access, 1, "подсказка с ID")
  contains(telegram_json_payload(no_access[1]).text, "Ваш Telegram ID: 555", "ID в подсказке")

  -- callback_query не ломает offset
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ callback_update(212, "action:close") })
  assert_eq(store_data.offset, 213, "offset учитывает callback_query")
  print("OK callback_query")
end

-- 19. Команды управления колонкой: /actions, /ping, /doh, /cmd, /say
do
  local function run_updates(updates)
    fetch_handler = function(url, opts)
      if url:find("/getUpdates", 1, true) then
        return { status = 200, ok = true, body = json_encode({ ok = true, result = updates }) }
      end
      if url:find("^https://api%.telegram%.org/bot") then
        return ok_telegram()
      end
      error("unexpected fetch: " .. tostring(url))
    end
    run_next_timer()
  end

  local function text_update(update_id, text, from_id)
    return {
      update_id = update_id,
      message = {
        message_id = update_id,
        date = 1798488000,
        chat = { id = from_id or 777 },
        from = { id = from_id or 777 },
        text = text,
      },
    }
  end

  local function last_send_payload()
    local sm = telegram_calls("sendMessage")
    if #sm == 0 then error("нет sendMessage") end
    return telegram_json_payload(sm[#sm])
  end

  -- /actions: кнопки и макросы из voice-macros
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(100, "/actions") })
  local payload = last_send_payload()
  contains(payload.text, "Управление колонкой YaJarvis", "/actions заголовок")
  contains(payload.text, "Режим: озвучка", "/actions режим")
  assert_true(type(payload.reply_markup) == "table", "/actions с reply_markup")
  local rows = payload.reply_markup.inline_keyboard
  assert_true(type(rows) == "table" and #rows >= 4, "/actions строки кнопок")
  local flat = {}
  for _, row in ipairs(rows) do
    for _, btn in ipairs(row) do
      flat[#flat + 1] = tostring(btn.text) .. "|" .. tostring(btn.callback_data)
    end
  end
  local joined = table.concat(flat, "\n")
  contains(joined, "run:ping", "кнопка пинга")
  contains(joined, "run:doh", "кнопка DoH")
  contains(joined, "run:now", "кнопка Не_Shazam")
  contains(joined, "mode:cmd", "кнопка режима команды")
  contains(joined, "mode:say", "кнопка режима озвучки")
  contains(joined, "action:close", "кнопка закрытия")
  contains(joined, "macro:morning", "кнопка макроса morning")
  not_contains(joined, "disabled_one", "выключенный макрос скрыт")
  assert_eq(#say_log, 0, "/actions ничего не озвучивает")
  assert_true(#plugins_calls >= 1, "/actions спрашивает macro_list")
  assert_eq(plugins_calls[1].plugin_id, "voice-macros", "macro_list у voice-macros")
  assert_eq(plugins_calls[1].tool, "macro_list", "инструмент macro_list")

  -- /ping: команда через «мозг» колонки и озвучка ответа
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(101, "/ping") })
  assert_eq(#ask_log, 1, "/ping вызывает jarvis.ask")
  assert_eq(ask_log[1].text, "проверь пинг", "текст для jarvis.ask")
  assert_eq(ask_log[1].options.speak, false, "ask без собственной озвучки")
  assert_eq(#say_log, 1, "/ping озвучивает ответ")
  contains(say_log[1], "ответ на: проверь пинг", "озвучен ответ ассистента")
  contains(last_send_payload().text, "Проверка пинга", "подтверждение пинга")

  -- /doh: прямой вызов doh-checker и отчёт в чат
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(102, "/doh") })
  assert_eq(#plugins_calls, 1, "/doh вызывает doh-checker")
  assert_eq(plugins_calls[1].plugin_id, "doh-checker", "плагин DoH")
  assert_eq(plugins_calls[1].tool, "dns_check_ai", "инструмент dns_check_ai")
  local doh_text = last_send_payload().text
  contains(doh_text, "Проверка DoH", "заголовок отчёта DoH")
  contains(doh_text, "dns.comss.one", "рабочий сервер в отчёте")
  contains(doh_text, "Лучший под ИИ", "лучший сервер в отчёте")
  assert_eq(#say_log, 1, "/doh коротко озвучивает итог")
  contains(say_log[1], "dns.comss.one", "озвучен лучший сервер")

  -- /doh при недоступном doh-checker: понятная ошибка, без падения
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    plugins_handler = function()
      return { ok = false, error = "Плагин «doh-checker» выключен", code = "not_found" }
    end,
  })
  run_updates({ text_update(103, "/doh") })
  contains(last_send_payload().text, "Не удалось проверить DoH", "ошибка вызова doh-checker")
  contains(last_send_payload().text, "not_found", "код ошибки плагина")
  assert_eq(#say_log, 0, "при ошибке DoH не озвучивает")

  -- /cmd без текста включает режим на 2 минуты
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(104, "/cmd") })
  assert_eq(store_data.mode, "cmd", "режим команды сохранён")
  assert_eq(store_data.mode_until, 1798488000000 + 120000, "режим команды на 2 минуты")
  contains(last_send_payload().text, "Режим команды включён на 2 минуты", "подтверждение режима")

  -- следующее сообщение выполняется как команда и сбрасывает режим
  run_updates({ text_update(105, "включи свет в комнате") })
  assert_eq(#ask_log, 1, "сообщение в режиме команды идёт в jarvis.ask")
  assert_eq(ask_log[1].text, "включи свет в комнате", "текст команды")
  assert_eq(store_data.mode, nil, "режим команды сброшен после выполнения")
  assert_eq(store_data.mode_until, nil, "таймер режима очищен")
  assert_eq(#say_log, 1, "ответ команды озвучен")
  contains(last_send_payload().text, "Команда выполнена", "подтверждение выполнения")

  -- /cmd с текстом выполняет сразу и не включает режим
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(106, "/cmd проверь погоду") })
  assert_eq(#ask_log, 1, "/cmd с текстом сразу вызывает ask")
  assert_eq(ask_log[1].text, "проверь погоду", "аргумент команды")
  assert_eq(store_data.mode, nil, "режим не включается при аргументе")
  contains(last_send_payload().text, "Команда выполнена", "ответ на /cmd с текстом")

  -- истёкший режим команды трактуется как озвучка
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    store = { mode = "cmd", mode_until = 1798488000000 - 1000 },
  })
  run_updates({ text_update(107, "просто текст") })
  assert_eq(#ask_log, 0, "истёкший режим не вызывает ask")
  assert_eq(#say_log, 1, "истёкший режим озвучивает текст")
  assert_eq(store_data.mode, nil, "истёкший режим очищен")

  -- /say выключает режим команды
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    store = { mode = "cmd", mode_until = 1798488000000 + 60000 },
  })
  run_updates({ text_update(108, "/say") })
  assert_eq(store_data.mode, nil, "/say сбрасывает режим")
  contains(last_send_payload().text, "Режим озвучки включён", "подтверждение /say")

  -- /status показывает режим
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(109, "/status") })
  contains(last_send_payload().text, "Режим: озвучка", "/status режим")

  -- /help перечисляет новые команды
  reset_env({ listen_enabled = true, allowed_users = "777" })
  run_updates({ text_update(110, "/help") })
  local help_text = last_send_payload().text
  contains(help_text, "/actions", "help упоминает /actions")
  contains(help_text, "/cmd", "help упоминает /cmd")
  contains(help_text, "/doh", "help упоминает /doh")

  -- без права ask: понятная ошибка
  reset_env({ listen_enabled = true, allowed_users = "777", ask_missing = true })
  run_updates({ text_update(111, "/ping") })
  contains(last_send_payload().text, "jarvis.ask недоступен", "подсказка про право ask")
  assert_eq(#say_log, 0, "без ask ничего не озвучено")

  -- ask вернул ошибку
  reset_env({
    listen_enabled = true,
    allowed_users = "777",
    ask_handler = function() return { ok = false, error = "LLM offline" } end,
  })
  run_updates({ text_update(112, "/ping") })
  contains(last_send_payload().text, "LLM offline", "ошибка ask показана в чате")

  -- без права plugins: /actions без макросов, /doh с ошибкой
  reset_env({ listen_enabled = true, allowed_users = "777", plugins_missing = true })
  run_updates({ text_update(113, "/actions") })
  payload = last_send_payload()
  contains(payload.text, "Управление колонкой", "/actions работает без plugins")
  flat = {}
  for _, row in ipairs(payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do flat[#flat + 1] = tostring(btn.callback_data) end
  end
  joined = table.concat(flat, "\n")
  contains(joined, "run:ping", "базовые кнопки без plugins")
  not_contains(joined, "macro:", "макросов без plugins нет")
  run_updates({ text_update(114, "/doh") })
  contains(last_send_payload().text, "jarvis.plugins.call недоступен", "подсказка про право plugins")
  print("OK команды управления")
end

-- 21. «Не_Shazam»: голосовой командой отправляет трек и исполнителя в Telegram
do
  local function run_updates(updates)
    fetch_handler = function(url, opts)
      if url:find("/getUpdates", 1, true) then
        return { status = 200, ok = true, body = json_encode({ ok = true, result = updates }) }
      end
      if url:find("^https://api%.telegram%.org/bot") then
        return ok_telegram()
      end
      error("unexpected fetch: " .. tostring(url))
    end
    run_next_timer()
  end

  local function last_send_payload()
    local sm = telegram_calls("sendMessage")
    if #sm == 0 then error("нет sendMessage") end
    return telegram_json_payload(sm[#sm])
  end

  local function track_ask()
    return function(text)
      return { ok = true, answer = "Играет «Кукла», исполнитель Кино." }
    end
  end

  reset_env({ ask_handler = track_ask() })
  local reply = plugin.command("отправь в тг что играет")
  contains(reply, "Отправил в Telegram", "Не_Shazam ответ команды")
  assert_eq(#ask_log, 1, "Не_Shazam спрашивает ассистента")
  assert_eq(ask_log[1].text, "что сейчас играет", "текст вопроса о треке")
  assert_eq(ask_log[1].options.speak, false, "ask без озвучки")
  local now_payload = telegram_json_payload(telegram_calls("sendMessage")[1])
  contains(now_payload.text, "Не_Shazam", "заголовок Не_Shazam")
  contains(now_payload.text, "Кукла", "название трека в Telegram")
  contains(now_payload.text, "Кино", "исполнитель в Telegram")

  reset_env({ ask_handler = track_ask() })
  plugin.command("Не шазам")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "Кино", "фраза «не шазам»")

  reset_env({ ask_handler = track_ask() })
  plugin.command("скинь в телеграм какая песня играет")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "Кукла", "какая песня играет")

  reset_env({ ask_handler = track_ask() })
  local tool_now = call_tool("now_playing", {})
  assert_true(tool_now.ok, "tool now_playing ok")
  assert_eq(tool_now.now_playing, "Играет «Кукла», исполнитель Кино.", "tool now_playing возвращает трек")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "Кино", "tool now_playing отправил трек")

  reset_env({ ask_handler = function()
    return { ok = true, answer = "Сейчас ничего не играет. Сначала включите песню из Яндекс Музыки или YouTube." }
  end })
  plugin.command("что играет в тг")
  contains(telegram_json_payload(telegram_calls("sendMessage")[1]).text, "ничего не играет", "ничего не играет")

  reset_env({ listen_enabled = true, allowed_users = "777", ask_handler = track_ask() })
  run_updates({ {
    update_id = 115,
    message = {
      message_id = 115,
      date = 1798488000,
      chat = { id = 777 },
      from = { id = 777 },
      text = "/now",
    },
  } })
  contains(last_send_payload().text, "Кино", "/now отправляет трек")

  reset_env({ ask_missing = true })
  local no_ask = plugin.command("не шазам")
  contains(no_ask, "jarvis.ask недоступен", "Не_Shazam без права ask")
  assert_eq(#calls, 0, "без ask в Telegram ничего не уходит")

  reset_env()
  assert_eq(plugin.command("что играет"), nil, "без telegram-упоминания обычный вопрос не перехватывается")
  print("OK Не_Shazam")
end

-- 22. send_document: документы .html, .md, .txt через sendDocument
do
  reset_env()
  local html = "<!DOCTYPE html><html><body><h1>Привет</h1></body></html>"
  local res = call_tool("send_document", {
    filename = "story.html",
    content = html,
    caption = "Рассказ",
  })
  assert_true(res.ok, "send_document ok")
  assert_eq(res.text, "Файл story.html отправлен в Telegram.", "send_document текст")
  assert_eq(res.filename, "story.html", "send_document filename")
  assert_eq(res.message_id, 321, "send_document message_id")
  local dc = telegram_calls("sendDocument")
  assert_eq(#dc, 1, "один вызов sendDocument")
  assert_eq(dc[1].opts.method, "POST", "sendDocument POST")
  contains(dc[1].opts.headers["Content-Type"], "multipart/form-data; boundary=", "multipart Content-Type")
  local body = dc[1].opts.body
  contains(body, 'name="chat_id"', "chat_id в multipart")
  contains(body, "12345", "значение chat_id")
  contains(body, 'name="caption"', "caption в multipart")
  contains(body, "Рассказ", "значение caption")
  contains(body, 'name="document"; filename="story.html"', "имя документа")
  contains(body, "Content-Type: text/html; charset=utf-8", "MIME HTML")
  contains(body, html, "содержимое HTML")
  contains(last_status, "документ отправлен", "статус после документа")

  reset_env()
  res = call_tool("send_document", {
    filename = "инструкция по роутеру.md",
    content = "# Инструкция",
  })
  assert_true(res.ok, "send_document md ok")
  assert_true(res.filename:match("^_+%.md$") ~= nil, "кириллица заменена в имени файла")
  assert_true(res.filename:find("[А-Яа-яЁё]") == nil, "в имени файла нет кириллицы")
  local md_body = telegram_calls("sendDocument")[1].opts.body
  contains(md_body, "Content-Type: text/markdown; charset=utf-8", "MIME Markdown")
  contains(md_body, "# Инструкция", "UTF-8 содержимое md")
  not_contains(md_body, 'name="caption"', "без caption поля нет")

  reset_env()
  res = call_tool("send_document", { filename = "note", content = "текст", caption = string.rep("я", 1500) })
  assert_true(res.ok, "send_document txt ok")
  local txt_calls = telegram_calls("sendDocument")
  local cap = txt_calls[1].opts.body:match('name="caption"\r\n\r\n(.-)\r\n')
  assert_eq(utf8.len(cap), 1024, "caption обрезан до 1024 символов")
  contains(txt_calls[1].opts.body, 'filename="note.txt"', "без расширения добавляется .txt")
  contains(txt_calls[1].opts.body, "Content-Type: text/plain; charset=utf-8", "MIME txt")

  reset_env()
  res = call_tool("send_document", { filename = "", content = "x" })
  assert_eq(res.filename, "document.txt", "пустое имя -> document.txt")

  reset_env()
  res = call_tool("send_document", { filename = "a.html", content = "" })
  assert_false(res.ok, "пустое содержимое")
  assert_eq(res.error, "empty_content", "empty_content код")
  assert_eq(#calls, 0, "пустой документ не отправляется")

  reset_env()
  res = call_tool("send_document", { filename = "a.html", content = string.rep("a", 900 * 1024 + 1) })
  assert_false(res.ok, "слишком большой документ")
  assert_eq(res.error, "too_large", "too_large код")
  assert_eq(#calls, 0, "большой документ не отправляется")

  reset_env()
  res = call_tool("send_document", { filename = "a.html" })
  assert_false(res.ok, "нет content")
  assert_eq(res.error, "empty_content", "без content -> empty_content")

  reset_env()
  res = call_tool("send_document", nil)
  assert_false(res.ok, "нет аргументов")
  assert_eq(res.error, "invalid_args", "invalid_args код")

  reset_env({ bot_token = "", chat_id = "" })
  res = call_tool("send_document", { filename = "a.txt", content = "x" })
  assert_false(res.ok, "без настроек")
  assert_eq(res.error, "not_configured", "not_configured код")

  reset_env()
  fetch_handler = function() return error_telegram(400, "Bad Request: file is empty") end
  res = call_tool("send_document", { filename = "a.txt", content = "x" })
  assert_false(res.ok, "ошибка Telegram")
  assert_eq(res.error, "telegram_error", "telegram_error код")
  assert_true(type(res.text) == "string" and #res.text > 0, "понятный текст ошибки")
  print("OK send_document")
end


print("ALL TG-SENDER TESTS PASSED")
