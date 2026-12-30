local cjson = require('cjson')
local store = {}
local fetch_log = {}
local updates = {}
local timers = {}
local next_timer = 0
local plugin_list = {}
local plugin_calls = {}
local pending_async = {}
local pending_fetch_async = {}
local async_seq = 0
local todo_seen = {}
local says = {}
local asks = {}

local function deepcopy(v, seen)
  if type(v) ~= 'table' then return v end
  seen = seen or {}
  if seen[v] then return seen[v] end
  local out = {}
  seen[v] = out
  for k, x in pairs(v) do out[deepcopy(k, seen)] = deepcopy(x, seen) end
  return out
end

local function normalize(s)
  s = tostring(s or ''):lower():gsub('ё', 'е')
  s = s:gsub('[%p]+', ' '):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
  s = s:gsub('^джарвис ?', ''):gsub('^jarvis ?', ''):gsub('^алиса ?', '')
  return s
end

local function send_response()
  return { status = 200, ok = true, body = cjson.encode({ ok = true, result = { message_id = 1 } }) }
end

local fetch_handler = nil
jarvis = {
  settings = { bot_token = '123:abc', chat_id = '42', allowed_users = '42', listen_enabled = true },
  normalize = normalize,
  norm = normalize,
  status = function() end,
  log = function(t) print("LOG: " .. tostring(t)) end,
  now = function() return 1767000000000 end,
  urlencode = function(s) return (tostring(s):gsub('[^%w%-%._~]', function(c) return string.format('%%%02X', string.byte(c)) end)) end,
  random = function(a, b) return a end,
  json = { encode = cjson.encode, decode = cjson.decode },
  store = {
    get = function(k) return store[k] end,
    set = function(k, v) if v == nil then store[k] = nil else store[k] = deepcopy(v) end end,
  },
  timers = {
    after = function(ms, fn)
      next_timer = next_timer + 1
      timers[next_timer] = { ms = ms, fn = fn }
      return next_timer
    end,
    cancel = function(id) timers[id] = nil end,
  },
  say = function(text) says[#says + 1] = text; return true end,
  ask = function(text, opts) asks[#asks + 1] = { text = text, opts = opts }; return { ok = true, answer = 'Текущий трек: Test - Song' } end,
  transcribe = function(b64, opts) return { ok = true, text = 'голосовая команда' } end,
  plugins = {
    list = function() return plugin_list end,
    call = function(id, tool, args, opts)
      local key = id .. '/' .. tool
      local fn = plugin_calls[key]
      if fn then
        local r = fn(args, opts)
        return { ok = true, result = r }
      end
      return { ok = false, error = 'not found', code = 'not_found' }
    end,
    call_async = function(id, tool, args, opts, cb)
      async_seq = async_seq + 1
      pending_async[#pending_async + 1] = { id = id, tool = tool, args = args, opts = opts, cb = cb }
      return 'async-' .. async_seq
    end,
  },
  fetch_async = function(url, opts, cb)
    table.insert(fetch_log, { url = url, opts = opts })
    pending_fetch_async[#pending_fetch_async + 1] = { url = url, opts = opts, cb = cb }
    return 'fetch-async-' .. tostring(#pending_fetch_async)
  end,
  fetch = function(url, opts)
    table.insert(fetch_log, { url = url, opts = opts })
    if fetch_handler then
      local r = fetch_handler(url, opts)
      if r ~= nil then return r end
    end
    if url:find('/getUpdates', 1, true) then
      local list = updates
      updates = {}
      return { status = 200, ok = true, body = cjson.encode({ ok = true, result = list }) }
    end
    return send_response()
  end,
}
package.loaded['cjson'] = cjson

local plugin = dofile('main.lua')
plugin.init()

local function run_timer(id)
  local t = timers[id]
  assert(t, 'timer exists')
  timers[id] = nil
  t.fn()
end

local function flush_async()
  local guard = 0
  while #pending_async > 0 do
    guard = guard + 1
    assert(guard < 100, 'async loop')
    local e = table.remove(pending_async, 1)
    local key = e.id .. '/' .. e.tool
    local fn = plugin_calls[key]
    if fn then
      local ok, r = pcall(fn, e.args, e.opts)
      if ok then e.cb({ ok = true, result = r })
      else e.cb({ ok = false, error = tostring(r), code = 'error' }) end
    else
      e.cb({ ok = false, error = 'not found', code = 'not_found' })
    end
  end
end

local function last_send_text()
  for i = #fetch_log, 1, -1 do
    local e = fetch_log[i]
    if e.url:find('/sendMessage', 1, true) then
      local ok, d = pcall(cjson.decode, e.opts.body)
      if ok then return d.text, d end
    end
  end
  return nil
end

local function last_edit_text()
  for i = #fetch_log, 1, -1 do
    local e = fetch_log[i]
    if e.url:find('/editMessageText', 1, true) then
      local ok, d = pcall(cjson.decode, e.opts.body)
      if ok then return d.text end
    end
  end
  return nil
end

local function sends()
  local out = {}
  for _, e in ipairs(fetch_log) do
    if e.url:find('/sendMessage', 1, true) then
      local ok, d = pcall(cjson.decode, e.opts.body)
      if ok then table.insert(out, d.text) end
    end
  end
  return out
end

local function clear_log() fetch_log = {}; says = {}; asks = {} end

-- Tests
local fail = 0
local function check(name, cond, extra)
  if not cond then fail = fail + 1; print('FAIL: ' .. name .. (extra and (' :: ' .. tostring(extra)) or '')) else print('ok: ' .. name) end
end

local function flush_fetch_async()
  while #pending_fetch_async > 0 do
    local e = table.remove(pending_fetch_async, 1)
    if e.cb then e.cb({ ok = true, status = 200, body = '{"ok":true,"result":true}' }) end
  end
end

-- 0. bot command menu sync (async)
flush_fetch_async()
local saw_set_commands, saw_state_command, saw_menu_button = false, false, false
for _, e in ipairs(fetch_log) do
  if e.url:find('/setMyCommands', 1, true) then
    saw_set_commands = true
    local ok, d = pcall(cjson.decode, e.opts.body)
    if ok and type(d.commands) == 'table' then
      for _, c in ipairs(d.commands) do
        if c.command == 'state' then saw_state_command = true end
      end
    end
  end
  if e.url:find('/setChatMenuButton', 1, true) then saw_menu_button = true end
end
check('bot menu registers setMyCommands', saw_set_commands)
check('bot menu includes /state', saw_state_command)
check('bot menu sets commands button', saw_menu_button)

-- 1. command send text
clear_log()
local reply = plugin.command('отправь в телеграм привет мир')
check('command send text reply', reply == 'Отправил в Telegram.', reply)
local sent, payload = last_send_text()
check('command send payload', sent == 'привет мир', sent)
check('disable_notification false', payload and payload.disable_notification == false)
check('link preview disabled', payload and payload.link_preview_options and payload.link_preview_options.is_disabled == true)

-- 2. send tool invalid args
clear_log()
local r = plugin.tools[3].handler({})
check('send tool empty args not sent', r and r.ok == false, r and r.text)
check('send tool no request', #fetch_log == 0, #fetch_log)

-- 3. search tool invalid args
clear_log()
local sr = plugin.tools[1].handler({})
check('search tool empty args not searching', sr and sr.ok == false, sr and sr.text)

-- 4. long text chunking via send tool
clear_log()
local long = string.rep('a', 4095) .. '😀' .. string.rep('b', 5000)
local tr = plugin.tools[3].handler({ text = long })
check('long text sent', tr and tr.ok == true, tr and tr.text)
local s = sends()
check('long text chunks count', #s >= 2, #s)
check('long text joined equal', table.concat(s) == long, #table.concat(s) .. ' vs ' .. #long)
for i, chunk in ipairs(s) do
  local units = 0
  for _, cp in utf8.codes(chunk) do units = units + (cp > 65535 and 2 or 1) end
  check('chunk ' .. i .. ' <= 4096 units', units <= 4096, units)
end

-- 5. long text over total limit
clear_log()
local huge = string.rep('a', 32769)
local hr = plugin.tools[3].handler({ text = huge })
check('over total limit rejected', hr and hr.ok == false, hr and hr.text)
check('over total no request', #fetch_log == 0, #fetch_log)

-- 6. document tool
clear_log()
local dr = plugin.tools[5].handler({ filename = 'note.md', content = '# hi', caption = 'cap' })
check('document sent', dr and dr.ok == true, dr and dr.text)
local doc_req = fetch_log[1]
check('document url', doc_req and doc_req.url:find('/sendDocument', 1, true) ~= nil)

-- 7. document too large
clear_log()
local big = string.rep('x', 900 * 1024 + 1)
local br = plugin.tools[5].handler({ filename = 'a.txt', content = big })
check('big document rejected', br and br.ok == false, br and br.text)

-- 8. callback access control and radio
plugin_list = {
  { id = 'radio', tools = { { name = 'radio_rs_list_stations' } } },
  { id = 'todo', tools = { { name = 'todo' } } },
  { id = 'internet-search', tools = { { name = 'internet_search' } } },
  { id = 'voice-macros', tools = { { name = 'macro_list' }, { name = 'macro_run' } } },
}
plugin_calls['radio/radio_rs_list_stations'] = function()
  return '1. DFM Rap (синонимы: рэп, rap; описание: хип-хоп)\n2. Like FM (синонимы: лайк; описание: поп)\nСтанция по умолчанию: «DFM Rap»\nЕсли человек не просил перечислять'
end
plugin_calls['todo/todo'] = function(args)
  todo_seen[#todo_seen + 1] = { action = args.action, text = args.text }
  if args.action == 'add' then
    return 'Добавил в список дел: ' .. tostring(args.text) .. '. Всего активных дел: 1.'
  elseif args.action == 'list' then
    return 'В списке дел 2: 1) Купить хлеб; 2) Позвонить маме.'
  elseif args.action == 'complete' then
    return 'Отметил как выполненное: ' .. tostring(args.text) .. '. Осталось дел: 1.'
  elseif args.action == 'remove' then
    return 'Удалил из списка дел: ' .. tostring(args.text) .. '.'
  end
  return 'TODO ' .. tostring(args.action) .. ' ' .. tostring(args.text)
end
plugin_calls['voice-macros/macro_list'] = function()
  return { macro_list = { { id = 'm1', name = 'Проверка сети', enabled = true } } }
end
plugin_calls['voice-macros/macro_run'] = function(args)
  return { ok = true, macro = 'Проверка сети', speech = 'Готово', text = 'Готово' }
end
-- init started an async macro_list request; finish it so the macro cache is warm
flush_async()

-- use polling path to process /radio list
clear_log()
updates = {
  { update_id = 100, message = { message_id = 5, date = 1767000000, chat = { id = 42, type = 'private' }, from = { id = 42 }, text = '/radio list' } },
}
local poll_id = next_timer  -- init scheduled timer id 1
run_timer(1)
local radio_msg = last_send_text()
check('radio list sent', radio_msg and radio_msg:find('DFM Rap', 1, true) ~= nil, radio_msg)
check('radio list stored', store['radio:42'] ~= nil)

-- callback press radio button
clear_log()
updates = {
  { update_id = 101, callback_query = { id = 'cb1', from = { id = 42 }, data = 'rad:2', message = { message_id = 10, chat = { id = 42 }, date = 1767000000 } } },
}
-- find latest poll timer (after previous poll it scheduled another)
local maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('radio callback asks', #asks == 1 and asks[1].text == 'включи радио Like FM', asks[1] and asks[1].text)
check('radio callback says answer', says[1] ~= nil, says[1])

-- 8b. /actions uses asynchronously loaded macro list
clear_log()
updates = { { update_id = 1001, message = { message_id = 20, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/actions' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local actions_text, actions_payload = last_send_text()
local has_macro_button = false
if actions_payload and actions_payload.reply_markup and actions_payload.reply_markup.inline_keyboard then
  for _, row in ipairs(actions_payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do
      if btn.callback_data == 'macro:m1' then has_macro_button = true end
    end
  end
end
check('actions menu has macro button', has_macro_button, actions_text)

-- 8c. Macro button runs macro_run asynchronously, not blocking on voice-macros
clear_log()
updates = { { update_id = 1002, callback_query = { id = 'cbm', from = { id = 42 }, data = 'macro:m1', message = { message_id = 21, chat = { id = 42 }, date = 1767000000 } } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('macro_run is async', #pending_async == 1, #pending_async)
check('macro result not sent before callback', last_send_text() == nil, last_send_text())
flush_async()
local macro_reply = last_send_text()
check('macro result sent after async callback', macro_reply and macro_reply:find('Проверка сети', 1, true) ~= nil, macro_reply)

-- 9. todo integration
clear_log()
updates = { { update_id = 1003, message = { message_id = 6, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/todo add купить хлеб' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('todo add sent', (last_send_text() or ''):find('Добавил в список дел: купить хлеб', 1, true) ~= nil, last_send_text())

-- 10. later lifecycle
clear_log()
plugin.command('сохрани на потом купить хлеб')
local note_seq = store['later_seq']
check('note saved', note_seq == 1, note_seq)
check('later store', store['later_v1'] and #store['later_v1'] == 1)
clear_log()
local r2 = plugin.command('покажи на потом')
check('notes shown', (last_send_text() or ''):find('купить хлеб', 1, true) ~= nil, last_send_text())

-- 11. mute permission
clear_log()
updates = { { update_id = 1004, message = { message_id = 7, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/mute 1' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('mute set', store['mute_until_ms'] ~= nil, store['mute_until_ms'])
check('mute msg', (last_send_text() or ''):find('выключена на 1 мин', 1, true) ~= nil, last_send_text())

-- 12. volume validation
clear_log()
updates = { { update_id = 1005, message = { message_id = 8, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/volume 15' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('invalid volume explains', (last_send_text() or ''):find('шаг 10', 1, true) ~= nil, last_send_text())
clear_log()
updates = { { update_id = 1006, message = { message_id = 9, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/volume 20' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('volume asks correct', #asks == 1 and asks[1].text == 'громкость на 2', asks[1] and asks[1].text)

-- 13. radio M3U import via fetch mock
clear_log()
fetch_handler = function(url, opts)
  if url:find('raw.githubusercontent.com', 1, true) then
    return { status = 200, ok = true, body = '#EXTM3U\n#EXTINF:-1 group-title="x",DFM Rap\nhttps://example.com/a.aac\n#EXTINF:-1,Like FM\nhttp://127.0.0.1/b\n' }
  end
end
updates = { { update_id = 1007, message = { message_id = 11, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/radio import https://raw.githubusercontent.com/user/repo/main/list.m3u | DFM Rap' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local found_doc = false
for _, e in ipairs(fetch_log) do if e.url:find('/sendDocument', 1, true) then found_doc = true end end

check('m3u catalog saved', store['radio_catalog_v1'] and #store['radio_catalog_v1'] == 1, store['radio_catalog_v1'] and #store['radio_catalog_v1'])
check('m3u document sent', found_doc)
check('m3u filtered loopback', store['radio_catalog_v1'] and store['radio_catalog_v1'][1].url == 'https://example.com/a.aac', store['radio_catalog_v1'] and store['radio_catalog_v1'][1] and store['radio_catalog_v1'][1].url)
fetch_handler = nil

-- 14. unknown command returns help
clear_log()
updates = { { update_id = 1008, message = { message_id = 12, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/nope' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('unknown command help', (last_send_text() or ''):find('Неизвестная команда', 1, true) ~= nil, last_send_text())

-- 15. now playing too broad?
clear_log()
local np = plugin.command('шазам')
check('shazam works', (last_send_text() or ''):find('Не_Shazam', 1, true) ~= nil, last_send_text())
clear_log()
local np2 = plugin.command('расскажи про шазам и историю')
check('broad shazam not intercepted', np2 == nil, np2)



-- 17. Search result parsing (instructions + JSON array, and JSON object)
plugin_calls['internet-search/internet_search'] = function()
  return 'Пояснение. Ответь кратко.\n' .. cjson.encode({
    { title = 'T1', url = 'https://example.com/1', excerpt = 'E1' },
  })
end
clear_log()
local sr2 = plugin.tools[1].handler({ query = 'test' })
check('search tool array result', sr2 and sr2.ok == true, sr2 and sr2.text)
check('search sends title/url', (last_send_text() or ''):find('T1', 1, true) ~= nil and (last_send_text() or ''):find('https://example.com/1', 1, true) ~= nil, last_send_text())
plugin_calls['internet-search/internet_search'] = function()
  return cjson.encode({ results = { { title = 'T2', url = 'https://example.com/2', excerpt = 'E2' } } })
end
clear_log()
local sr3 = plugin.tools[1].handler({ query = 'test2' })
check('search tool object result', sr3 and sr3.ok == true, sr3 and sr3.text)
check('search object sends url', (last_send_text() or ''):find('https://example.com/2', 1, true) ~= nil, last_send_text())

-- 18. /radio import with no URL explains usage
clear_log()
updates = { { update_id = 1009, message = { message_id = 13, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/radio import' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('radio import without url explains', (last_send_text() or ''):find('Укажи URL M3U', 1, true) ~= nil, last_send_text())

-- 19. Shazam Latin/variant triggers
clear_log()
plugin.command('не shazam')
check('ne shazam triggers', (last_send_text() or ''):find('Не_Shazam', 1, true) ~= nil, last_send_text())

-- 20. Note limit is per chat
local ok_fill = true
for i = 1, 39 do
  local reply_note = plugin.command('сохрани на потом запись ' .. i)
  if reply_note ~= 'Сохранил на потом.' then ok_fill = false; print('fill stop at', i, reply_note); break end
end
check('fill 40 notes in chat 42', ok_fill)
local extra_reply = plugin.command('сохрани на потом ещё одна')
check('41st note in chat 42 rejected', extra_reply and extra_reply:find('уже 40 записей', 1, true) ~= nil, extra_reply)
plugin.configure({ bot_token = '123:abc', chat_id = '43', allowed_users = '43', listen_enabled = true })
flush_fetch_async()
local other_reply = plugin.command('сохрани на потом запись другого чата')
check('note in chat 43 accepted after chat 42 full', other_reply == 'Сохранил на потом.', other_reply)
local count_43 = 0
for _, n in ipairs(store['later_v1'] or {}) do if n.chat == '43' then count_43 = count_43 + 1 end end
check('chat 43 note stored separately', count_43 == 1, count_43)

-- 21. Todo list buttons and callback
plugin.configure({ bot_token = '123:abc', chat_id = '42', allowed_users = '42', listen_enabled = true })
flush_fetch_async()
flush_async()
clear_log()
updates = { { update_id = 2001, message = { message_id = 30, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/todo' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local todo_text, todo_payload = last_send_text()
check('todo list text', todo_text and todo_text:find('Купить хлеб', 1, true) ~= nil, todo_text)
local todo_done_cb, todo_del_cb = nil, nil
if todo_payload and todo_payload.reply_markup and todo_payload.reply_markup.inline_keyboard then
  for _, row in ipairs(todo_payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do
      if btn.callback_data and btn.callback_data:match('^todo:done:') and not todo_done_cb then todo_done_cb = btn.callback_data end
      if btn.callback_data and btn.callback_data:match('^todo:del:') and not todo_del_cb then todo_del_cb = btn.callback_data end
    end
  end
end
check('todo list has done/delete buttons', todo_done_cb ~= nil and todo_del_cb ~= nil)
clear_log()
updates = { { update_id = 2002, callback_query = { id = 'cbt', from = { id = 42 }, data = todo_done_cb or '', message = { message_id = 30, chat = { id = 42 }, date = 1767000000 } } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local saw_complete = false
for _, entry in ipairs(todo_seen) do
  if entry.action == 'complete' and entry.text == 'Купить хлеб' then saw_complete = true end
end
check('todo done button completes task', saw_complete)
check('todo callback updates message', (last_edit_text() or ''):find('Купить хлеб', 1, true) ~= nil, last_edit_text())

-- 22. Radio by genre/alias filter and exact station start
clear_log()
updates = { { update_id = 2003, message = { message_id = 31, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/radio хип-хоп' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local genre_text, genre_payload = last_send_text()
check('radio genre filter finds DFM Rap', genre_text and genre_text:find('DFM Rap', 1, true) ~= nil, genre_text)
check('radio genre filter excludes Like FM', genre_text and not genre_text:find('Like FM', 1, true), genre_text)
local genre_has_button = false
if genre_payload and genre_payload.reply_markup and genre_payload.reply_markup.inline_keyboard then
  for _, row in ipairs(genre_payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do
      if btn.callback_data == 'rad:1' then genre_has_button = true end
    end
  end
end
check('radio genre filter has station button', genre_has_button)
clear_log()
updates = { { update_id = 2004, message = { message_id = 32, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/radio Like FM' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('radio exact name starts station', #asks == 1 and asks[1].text == 'включи радио Like FM', asks[1] and asks[1].text)

-- 23. Todo delete button removes task
clear_log()
updates = { { update_id = 2005, message = { message_id = 33, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/todo' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local _, del_payload = last_send_text()
local del_cb = nil
if del_payload and del_payload.reply_markup and del_payload.reply_markup.inline_keyboard then
  for _, row in ipairs(del_payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do
      if btn.callback_data and btn.callback_data:match('^todo:del:') and not del_cb then del_cb = btn.callback_data end
    end
  end
end
check('todo list has delete callback', del_cb ~= nil)
clear_log()
updates = { { update_id = 2006, callback_query = { id = 'cbdel', from = { id = 42 }, data = del_cb or '', message = { message_id = 33, chat = { id = 42 }, date = 1767000000 } } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local saw_remove = false
for _, entry in ipairs(todo_seen) do
  if entry.action == 'remove' and entry.text == 'Купить хлеб' then saw_remove = true end
end
check('todo delete button removes task', saw_remove)

-- 24. /state live status and refresh callback
clear_log()
updates = { { update_id = 2007, message = { message_id = 34, date = 1767000000, chat = { id = 42 }, from = { id = 42 }, text = '/state' } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local state_text, state_payload = last_send_text()
check('state shows heading and track', state_text and state_text:find('Состояние колонки', 1, true) ~= nil and state_text:find('Текущий трек: Test - Song', 1, true) ~= nil, state_text)
check('state asks without speaking', #asks > 0 and asks[#asks].opts and asks[#asks].opts.speak == false)
local state_buttons = {}
if state_payload and state_payload.reply_markup and state_payload.reply_markup.inline_keyboard then
  for _, row in ipairs(state_payload.reply_markup.inline_keyboard) do
    for _, btn in ipairs(row) do state_buttons[btn.callback_data] = true end
  end
end
check('state has refresh/panel/control buttons', state_buttons['state:refresh'] and state_buttons['state:panel'] and state_buttons['eco:pause'] and state_buttons['eco:next'] and state_buttons['eco:vol_down'] and state_buttons['eco:vol_up'])
clear_log()
updates = { { update_id = 2008, callback_query = { id = 'cbs', from = { id = 42 }, data = 'state:refresh', message = { message_id = 34, chat = { id = 42 }, date = 1767000000 } } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
check('state refresh edits message', (last_edit_text() or ''):find('Состояние колонки', 1, true) ~= nil, last_edit_text())

-- 25. state refresh with unchanged text must not send a duplicate
local old_fetch_handler = fetch_handler
fetch_handler = function(url, opts)
  if url:find('/editMessageText', 1, true) then
    return { status = 400, ok = false, body = cjson.encode({
      ok = false, error_code = 400,
      description = 'Bad Request: message is not modified: specified new message content and reply markup are exactly the same',
    }) }
  end
end
clear_log()
updates = { { update_id = 2009, callback_query = { id = 'cbs2', from = { id = 42 }, data = 'state:refresh', message = { message_id = 34, chat = { id = 42 }, date = 1767000000 } } } }
maxid = 0; for id in pairs(timers) do if id > maxid then maxid = id end end
run_timer(maxid)
local duplicated = false
for _, e in ipairs(fetch_log) do if e.url:find('/sendMessage', 1, true) then duplicated = true end end
check('state refresh unchanged does not duplicate', not duplicated)
fetch_handler = old_fetch_handler

-- 16. Fuzz chunking: consistency and UTF-16 limits
math.randomseed(12345)
local alphabet = { 'a', 'b', ' ', '\n', 'ж', '😀', 'c' }
local fuzz_ok = true
for case = 1, 40 do
  clear_log()
  local parts = {}
  local count = math.random(1, 9000)
  for i = 1, count do parts[i] = alphabet[math.random(#alphabet)] end
  local text = table.concat(parts):gsub('^%s+', ''):gsub('%s+$', '')
  local units = 0
  for _, cp in utf8.codes(text) do units = units + (cp > 65535 and 2 or 1) end
  if units <= 32768 then
    local res = plugin.tools[3].handler({ text = text })
    local chunks = sends()
    local joined = table.concat(chunks)
    if not res.ok or joined ~= text then
      fuzz_ok = false
      print('FAIL: fuzz case ' .. case .. ' res=' .. tostring(res.ok) .. ' len ' .. #joined .. ' vs ' .. #text)
      break
    end
    for i, chunk in ipairs(chunks) do
      local cu = 0
      for _, cp in utf8.codes(chunk) do cu = cu + (cp > 65535 and 2 or 1) end
      if cu > 4096 then
        fuzz_ok = false
        print('FAIL: fuzz chunk too big case ' .. case .. ' chunk ' .. i .. ' units ' .. cu)
        break
      end
    end
    if not fuzz_ok then break end
  end
end
check('chunk fuzz consistency', fuzz_ok)

print(fail == 0 and 'ALL_TESTS_PASSED' or ('FAILED ' .. fail))
os.exit(fail == 0 and 0 or 1)
