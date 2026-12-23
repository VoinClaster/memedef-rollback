# Meme Defense — Rollback

Standalone cloud-save rollback for Meme Defense (Roblox). No key, no external server.
Executor: Potassium. Run in the **Lobby**.

## Запуск

```lua
local u = "https://raw.githubusercontent.com/VoinClaster/memedef-rollback/main/loader.lua"
loadstring(game:HttpGet(u))()
```

Дальше окно `Meme Defense | Rollback`:

1. **FREEZE** — замораживает облачный сейв (`SettingsEvents.adjust` → `pinnedEvolution = "\255\254"`). Статус должен стать жёлтым `FROZEN`.
2. Делаешь роллы / саммоны / рероллы — всё живёт только в памяти.
3. **SAVE** — снимает заморозку, изменения уходят в облако.
4. **ROLLBACK** — реджойн в тот же сервер, облако отдаёт старую версию сейва.

После ROLLBACK скрипт сам поднимается через `queue_on_teleport` (loader сохраняет `memedef_rb.lua` в workspace экзекутора).

## Файлы

- `loader.lua` — грузит и кэширует `memedef_rb.lua`
- `memedef_rb.lua` — сам чит (меню + логика)

Обновление: правишь `memedef_rb.lua` в репе — у всех новая версия при следующем запуске loader.lua.

## AUTO ROLL

Кнопка **AUTO ROLL** в окне:
- поле целей: через запятую — редкость (Mythic, Legendary), Shiny, ключ/текст трейта, имя юнита;
- жмёшь кнопку → сам морозит сейв, крутит по 1 пулу, читает новые юниты из памяти;
- совпало с целью → останавливается со статусом `ЦЕЛЬ ЕСТЬ - жми SAVE`;
- валюта в памяти кончилась → сам делает ROLLBACK (реджойн), скрипт возвращается через queue_on_teleport и продолжает крутить;
- лимит `AUTO.max = 300` пулов. Состояние (цели/вкл/счётчик) в `mdrb_auto.txt`.
