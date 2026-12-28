# Telegram и генерация картинок для YaJarvis

Плагин для [YaJarvis](https://github.com/newfpv/YaJarvis) — автор проекта **[newfpv (NewFPV)](https://github.com/newfpv)**.  
Автор плагина: **[zadik47-code](https://github.com/zadik47-code)**.

Отправляет текст в Telegram и генерирует картинки через Pollinations AI по одной голосовой команде или вызову инструмента из Gemini-агента. Работает без API-ключей для генератора: нужны только токен Telegram-бота и ваш `chat_id`.

## Что исправлено относительно черновика

- `entry` → `main: "main.lua"`; добавлены `min_core: "0.11.0"`, `category: "assistant"`, `icon: "link"`, `homepage`.
- `provides: ["command"]` не из схемы → `provides: ["commands", "tools"]`. `permissions`: `commands`, `tools`, `network`.
- `settings` должен быть **массивом** объектов с `key`/`label`/`hint`, а не объектом; поле `description` заменено на `hint`; токен объявлен как `password`; добавлена настройка `image_size`.
- Глобальные `configure`/`command`/`send`/`send_photo` заменены на таблицу `init`, `configure`, `command`, `tools` с `handler`; инструменты доступны через `jarvis.plugins.call("tg-sender", "send", ...)`, `send_photo` и дополнительный `draw_and_send`.
- `jarvis.fetch` и `jarvis.json.decode`/`encode` обёрнуты в `pcall`; ошибки сети, таймаута, `network_allow` и Telegram API переводятся в понятные сообщения; токен не попадает в ответы и журнал.
- Картинка из Pollinations скачивается с `response_encoding = "base64"` и загружается в Telegram через multipart `sendPhoto` — плагин проверяет HTTP-статус и тип изображения. Если Pollinations не отдал файл (лимит, перегрузка, сеть), плагин пробует отправить прямую ссылку в Telegram: её загрузит сервер Telegram.
- В черновике `if type(jarvis) == "table" and ...` и `jarvis.norm` использовались непоследовательно; здесь нормализация и настройки берутся из актуального рантайма YaJarvis.

## Установка и настройка

1. В Telegram откройте `@BotFather` → `/newbot` → задайте имя и username (должен оканчиваться на `bot`) → скопируйте HTTP API token.
2. Нажмите **Start** в созданном боте (иначе Telegram запретит боту писать первым).
3. Откройте `@userinfobot` → **Start** → скопируйте числовой ID. Для группы или канала добавьте бота администратором и укажите `chat_id` (обычно начинается с `-100`).
4. Скачайте `jarvis-plugin.zip` из релиза, установите в YaJarvis: «Плагины → Установить из файла».
5. В настройках плагина вставьте `bot_token` и `chat_id`, при необходимости измените `timeout_ms` и `image_size`.

## Голосовые команды

- Рисование (результат сразу уходит в Telegram):  
  «нарисуй кота в скафандре и скинь в телеграм», «сгенерируй картинку кота в космосе», «сделай изображение домика в горах и отправь в тг».  
  Также понимаются «нарисуй красную машину», «создай картинку …», «нарисуй картинку …»; хвосты «и скинь/отправь/пришли в телеграм/тг/телегу» и вежливые слова отрезаются от промпта.
- Отправка текста:  
  «отправь в телеграм купить хлеб», «скинь в тг купить масло в гараж», «пришли в телеграм привет», «напиши в телеграм …».
- Пустые команды («нарисуй», «отправь в телеграм») просят уточнить запрос и не обращаются к сети.
- Остальные фразы плагин не перехватывает (`nil`) — их обрабатывает Gemini-агент.

## Инструменты для Gemini-агента и `jarvis.plugins.call`

- `send` — `{ text = "..." }` (до 4096 символов). Отправляет текст в Telegram. Возвращает `{ ok, text, message_id?, error? }`.
- `send_photo` — `{ url = "https://...", caption? }`. Отправляет картинку по прямой HTTP/HTTPS-ссылке; подпись обрезается до 1024 символов.
- `draw_and_send` — `{ prompt = "...", caption? }`. Генерирует картинку через Pollinations AI и отправляет её в Telegram. Возвращает `{ ok, text, via = "upload"|"url_fallback", url, prompt, message_id?, warning?, error? }`.

Пример вызова из другого плагина:
```lua
local res = jarvis.plugins.call("tg-sender", "send", { text = "Купить хлеб" })
local pic = jarvis.plugins.call("tg-sender", "draw_and_send", { prompt = "кот в скафандре" })
```

## Настройки

| Ключ | Тип | По умолчанию | Назначение |
| :--- | :--- | :--- | :--- |
| `bot_token` | `password` | пусто | Токен Telegram-бота от `@BotFather` |
| `chat_id` | `text` | пусто | Числовой ID чата/пользователя/канала |
| `timeout_ms` | `number` | `7000` | Таймаут запроса к Telegram API, 2000–15000 мс |
| `image_size` | `number` | `1024` | Ширина и высота квадратной картинки Pollinations, 256–1536 px |

## Права и сеть

- `permissions`: `commands`, `tools`, `network`.
- `network_allow`: `api.telegram.org`, `image.pollinations.ai`. Других сетевых запросов нет.
- Токен бота уходит только на `api.telegram.org`; промпт — только на `image.pollinations.ai`.

## Важно про Pollinations AI (проверено 28.12.2026)

Черновик обещает «бесплатно, быстро и надёжно без ключей». На практике анонимный Pollinations сейчас ограничивает генерацию: в ответ на новый промпт он вернул HTTP 402 `FREE_LIMIT` с текстом «1 image every 45 seconds per network» и предлагал API-ключ, а также бывали HTTP 503 «The Classic API is at its limit right now». Поэтому:

- при проверке успешный ответ тоже был: HTTP 200, JPEG около 4 с (на запрос 1024×1024 Pollinations вернул 768×768);
- первая картинка обычно генерируется, но частые запросы подряд могут получить лимит;
- плагин показывает понятное сообщение про лимит/перегрузку и пробует резервный путь через прямую ссылку в Telegram;
- для гарантированной частой генерации понадобится API-ключ Pollinations или другой генератор;
- если `api.telegram.org` недоступен без VPN, включите VPN для плагинов в YaJarvis или используйте сеть, где Telegram API открыт.

## Файлы

- `plugin.json` — манифест.
- `main.lua` — плагин.
- `test.lua` — mock-тесты (команды, инструменты, multipart, fallback, ошибки Telegram, валидация, настройки, типы изображений).
- `test_manifest.py` — проверка манифеста и ограничений Lua-пакета.
- `jarvis-plugin.zip` — готовый пакет (`plugin.json` + `main.lua` в корне ZIP).

## Локальные проверки

```sh
luac5.4 -p main.lua
lua5.4 test.lua
python3 test_manifest.py
```

Ожидаемый результат: `ALL TG-SENDER TESTS PASSED` и `MANIFEST TESTS PASSED`.

## Ограничения и проверка на устройстве

- Проверка на реальной колонке и с настоящим токеном Telegram ещё не выполнялась: нужны установка ZIP в YaJarvis v0.11.8, настройка бота, проверка отправки текста, загрузки картинки multipart, fallback по ссылке и озвучивания ответов.
- Лимит Pollinations — 1 изображение в 45 секунд на сеть (актуально на дату проверки); при лимите или 503 возможен только fallback через Telegram.
- `send_photo` по ссылке доверяет загрузку серверу Telegram; ссылки с логином/паролем и не-HTTP(S) отклоняются.
- Токен хранится в настройках YaJarvis как `password`; не публикуйте его в логах и issue.

## Публикация

- Репозиторий: https://github.com/zadik47-code/yajarvis-tg-sender
- Релиз: https://github.com/zadik47-code/yajarvis-tg-sender/releases/tag/v1.0.0 (`jarvis-plugin.zip` во вложении).
