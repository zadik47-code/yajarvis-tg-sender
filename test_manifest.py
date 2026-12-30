#!/usr/bin/env python3
"""Проверка plugin.json и Lua-пакета «Telegram-диспетчер YaJarvis» под YaJarvis 0.11.8."""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent
VALID_CATEGORIES = {
    "assistant", "home", "media", "info", "productivity",
    "dev", "fun", "system", "other",
}
VALID_ICONS = {
    "puzzle", "shield", "cloud", "wifi", "home", "bolt", "music", "radio",
    "mic", "speaker", "voice", "moon", "heart", "search", "tune", "link",
    "list", "refresh", "play", "done",
}
ALLOWED_PROVIDES = {
    "tools", "commands", "events", "llm", "stt", "local_stt", "tts", "music",
}
ALLOWED_LUA_PERMISSIONS = {
    "commands", "tools", "events", "say", "ask", "transcribe",
    "network", "storage", "timers", "plugins", "spectrum", "udp",
    "station_diagnostics", "dialog",
}
VALID_SETTING_TYPES = {"text", "textarea", "password", "bool", "select", "number", "range"}
OFFICIAL_IDS = {
    "chatgpt", "openai", "gemini", "grok", "elevenlabs", "homeassistant",
    "yandexhome", "smartlife", "xiaomi", "vpn", "youtube", "training", "vosk",
    "yandex-music", "telegram", "weather", "currency", "dice",
}
CORE_TOOLS = {
    "smart_home", "play_music", "music_control", "alice_command",
    "recall_conversation", "edit_memory", "switch_profile", "review_current_wake",
    "home_assistant", "xiaomi_home", "smart_life",
}
EXPECTED_HOSTS = {"api.telegram.org", "raw.githubusercontent.com"}
EXPECTED_TOOLS = {"send", "send_link", "now_playing", "send_document", "search_and_send"}


def fail(msg):
    print(f"FAIL: {msg}", file=sys.stderr)
    raise SystemExit(1)


def valid_id(value):
    return isinstance(value, str) and 2 <= len(value) <= 32 and re.fullmatch(
        r"[a-z0-9][a-z0-9-]*", value
    ) is not None


def main():
    manifest = json.loads((ROOT / "plugin.json").read_text(encoding="utf-8"))
    main_name = manifest.get("main")
    main_lua = ROOT / main_name if isinstance(main_name, str) else None
    if not main_lua or not main_lua.is_file():
        fail(f"нет файла {main_name!r}")
    if main_lua.stat().st_size > 512 * 1024:
        fail("main.lua больше 512 КБ")

    pid = manifest.get("id")
    if not valid_id(pid) or pid in OFFICIAL_IDS:
        fail(f"некорректный или зарезервированный id {pid!r}")
    for field in ("name", "version", "description", "author"):
        if not str(manifest.get(field, "")).strip():
            fail(f"пустое поле {field}")
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})", str(manifest.get("author", ""))):
        fail(f"author должен быть GitHub-логином: {manifest.get('author')!r}")
    if manifest.get("author") == "newfpv":
        fail("author плагина — zadik47-code, а не автор YaJarvis")
    if not re.fullmatch(r"\d+\.\d+\.\d+", str(manifest.get("version", ""))):
        fail("version должен быть SemVer")
    if manifest.get("version") != "1.4.1":
        fail(f"ожидается версия 1.4.1: {manifest.get('version')!r}")
    if manifest.get("kind") != "lua" or manifest.get("main") != "main.lua":
        fail("ожидается kind=lua и main=main.lua")
    if manifest.get("api") != 1:
        fail("для Lua ожидается api=1")
    if manifest.get("category") not in VALID_CATEGORIES:
        fail(f"некорректная category {manifest.get('category')!r}")
    if manifest.get("icon") not in VALID_ICONS:
        fail(f"некорректная icon {manifest.get('icon')!r}")
    min_core = manifest.get("min_core", "")
    if not re.fullmatch(r"\d+\.\d+\.\d+", min_core) or tuple(
        map(int, min_core.split("."))
    ) > (0, 11, 8):
        fail(f"min_core {min_core!r} должен быть не новее 0.11.8")

    provides = manifest.get("provides", [])
    if not isinstance(provides, list) or set(provides) != {"commands", "tools"}:
        fail(f"provides должен быть ['commands', 'tools']: {provides!r}")
    if not set(provides) <= ALLOWED_PROVIDES:
        fail(f"неизвестные provides: {provides!r}")
    permissions = manifest.get("permissions", [])
    expected_permissions = {
        "commands", "tools", "network", "storage", "timers", "say", "ask",
        "transcribe", "plugins",
    }
    if set(permissions) != expected_permissions or len(permissions) != len(expected_permissions):
        fail(f"permissions должны быть ровно {sorted(expected_permissions)}: {permissions!r}")
    extra = set(permissions) - ALLOWED_LUA_PERMISSIONS
    if extra:
        fail(f"неизвестные permissions: {sorted(extra)}")
    if "network" not in permissions:
        fail("для jarvis.fetch нужно право network")
    allow = manifest.get("network_allow", [])
    if not isinstance(allow, list) or set(allow) != EXPECTED_HOSTS:
        fail(f"network_allow должен быть {sorted(EXPECTED_HOSTS)}: {allow!r}")
    for rule in allow:
        if not isinstance(rule, str) or rule.startswith("*.") or "/" in rule or "://" in rule:
            fail(f"неожиданное правило network_allow: {rule!r}")
    if "entry" in manifest:
        fail("устаревшее поле entry: нужно main")

    settings = manifest.get("settings", [])
    if not isinstance(settings, list):
        fail("settings должен быть массивом объектов, а не объектом")
    seen_keys = set()
    settings_by_key = {}
    for s in settings:
        if not isinstance(s, dict):
            fail("элемент settings должен быть объектом")
        key = s.get("key", "")
        if not re.fullmatch(r"[A-Za-z0-9_.-]{1,64}", key) or key in seen_keys:
            fail(f"некорректный или повторный ключ settings: {key!r}")
        seen_keys.add(key)
        settings_by_key[key] = s
        if not str(s.get("label", "")).strip():
            fail(f"settings.{key}: пустой label")
        kind = s.get("type", "")
        if kind not in VALID_SETTING_TYPES:
            fail(f"settings.{key}: неизвестный тип {kind!r}")
        if "description" in s:
            fail(f"settings.{key}: поле description не из схемы, есть label/hint")
        if not str(s.get("hint", "")).strip():
            fail(f"settings.{key}: пустой hint")
        if kind == "password" and s.get("default", "") != "":
            fail(f"settings.{key}: у password не должен быть непустой default")
        if kind == "number":
            lo, hi = s.get("min"), s.get("max")
            if lo is None or hi is None or hi <= lo:
                fail(f"settings.{key}: нужны корректные min/max")
            default = s.get("default")
            if not isinstance(default, (int, float)):
                fail(f"settings.{key}: default для number должен быть числом")
            if default < lo or default > hi:
                fail(f"settings.{key}: default вне диапазона min..max")
    for required_key in (
        "bot_token", "chat_id", "timeout_ms",
        "listen_enabled", "allowed_users", "poll_interval_s",
    ):
        if required_key not in settings_by_key:
            fail(f"нет настройки {required_key}")
    for secret_key in ("bot_token", "chat_id"):
        if not settings_by_key[secret_key].get("required"):
            fail(f"settings.{secret_key}: ожидается required=true")
    if settings_by_key["bot_token"].get("type") != "password":
        fail("bot_token должен быть type=password")
    if settings_by_key["chat_id"].get("type") != "text":
        fail("chat_id должен быть type=text")
    for num_key in ("timeout_ms", "poll_interval_s"):
        if settings_by_key[num_key].get("type") != "number":
            fail(f"{num_key} должен быть type=number")
    if settings_by_key["listen_enabled"].get("type") != "bool":
        fail("listen_enabled должен быть type=bool")
    if settings_by_key["allowed_users"].get("type") != "text":
        fail("allowed_users должен быть type=text")
    if settings_by_key["listen_enabled"].get("default") is not False:
        fail("listen_enabled по умолчанию должен быть false")
    if not (1 <= settings_by_key["poll_interval_s"].get("min", 0)
            and settings_by_key["poll_interval_s"].get("max", 0) <= 60):
        fail("poll_interval_s должен быть в диапазоне 1..60")

    actions = manifest.get("actions", [])
    if actions:
        if not isinstance(actions, list) or len(actions) > 16:
            fail("actions должно быть не больше 16")

    lua = main_lua.read_text(encoding="utf-8")
    for needle in (
        "jarvis.fetch", "jarvis.json.encode", "jarvis.json.decode",
        "jarvis.urlencode", "jarvis.random", "jarvis.say", "jarvis.transcribe",
        "jarvis.store.get", "jarvis.store.set", "jarvis.ask", "jarvis.plugins",
        "jarvis.timers.after", "jarvis.timers.cancel",
        "tools =", "handler = function", "command = function",
        "init = function", "configure = function", "getUpdates", "getFile",
        "api.telegram.org",
        "send", "send_link", "now_playing", "send_document", "search_and_send",
        "sendDocument", "Не_Shazam",
        "answerCallbackQuery", "editMessageText", "deleteMessage",
        "callback_query",
    ):
        if needle not in lua:
            fail(f"в main.lua нет {needle}")
    fetch_lines = [
        line for line in lua.splitlines()
        if ("jarvis.fetch" in line or "jarvis.fetch_async" in line)
        and "type(jarvis.fetch" not in line
    ]
    if not fetch_lines:
        fail("в main.lua нет вызовов jarvis.fetch")
    for line in fetch_lines:
        if "pcall(jarvis.fetch" not in line:
            fail(f"jarvis.fetch не в pcall: {line.strip()}")
    if "pcall(jarvis.json.decode" not in lua:
        fail("jarvis.json.decode не в pcall")
    if "pcall(jarvis.json.encode" not in lua:
        fail("jarvis.json.encode не в pcall")
    if "pcall(jarvis.say" not in lua:
        fail("jarvis.say не в pcall")
    if "pcall(jarvis.transcribe" not in lua:
        fail("jarvis.transcribe не в pcall")
    if "pcall(jarvis.store.get" not in lua:
        fail("jarvis.store.get не в pcall")
    if "pcall(jarvis.store.set" not in lua:
        fail("jarvis.store.set не в pcall")
    if "pcall(jarvis.timers.after" not in lua:
        fail("jarvis.timers.after не в pcall")
    if "pcall(jarvis.ask" not in lua:
        fail("jarvis.ask не в pcall")
    if "pcall(jarvis.plugins.call" not in lua:
        fail("jarvis.plugins.call не в pcall")
    for forbidden in (
        "os.", "io.", "require(", "dofile(", "loadfile(", "collectgarbage",
        "package.", "debug.", "coroutine", "os.date", "os.time",
    ):
        if forbidden in lua:
            fail(f"в main.lua не должно быть {forbidden}")
    for tool_name in re.findall(r'name\s*=\s*"([^"]+)"', lua):
        if tool_name in CORE_TOOLS:
            fail(f"инструмент {tool_name!r} конфликтует с CORE_TOOLS")
    if set(re.findall(r'name\s*=\s*"(send|send_link|now_playing|send_document|search_and_send)"', lua)) != EXPECTED_TOOLS:
        fail("в main.lua должны быть инструменты send, send_link, now_playing, send_document, search_and_send")

    hosts = set(re.findall(r"https://([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)", lua))
    if not hosts:
        fail("не найдены HTTPS-хосты в main.lua")
    if not hosts <= (EXPECTED_HOSTS | {"music.yandex.ru"}):
        fail(f"в main.lua есть хосты вне network_allow: {sorted(hosts - (EXPECTED_HOSTS | {"music.yandex.ru"}))}")
    for host in {"api.telegram.org"}:
        if host not in hosts:
            fail(f"в main.lua не используется хост {host}")

    for removed in ("image.pollinations.ai", "image_size", "send_photo", "draw_and_send", "sendPhoto"):
        if removed in lua or removed in (ROOT / "plugin.json").read_text(encoding="utf-8"):
            fail(f"в пакете осталась удалённая функция {removed}")

    print("MANIFEST TESTS PASSED")
    print(f"id={pid} version={manifest['version']} min_core={min_core} permissions={permissions}")
    print(f"provides={provides} network_allow={allow} settings={sorted(seen_keys)}")


if __name__ == "__main__":
    main()
