# musik API

Base URL: `http://127.0.0.1:8787`  
Машиночитаемая спецификация: [`GET /api/openapi.json`](/api/openapi.json). Её источник — `player/internal/api/openapi.json`; `docs/openapi.yaml` — тот же документ. Тест `TestEmbeddedOpenAPIMatchesRegisteredRoutes` сверяет пути с таблицей `apiRoutes`.

JSON, кроме стрима, обложек, фото, `POST /api/library/upload` и `POST /api/services/yandex/files`. Ошибка: `{"error":"…","code":"…"}`.

Маршрут принадлежит одному scope. Middleware читает эту таблицу, а не отдельный список префиксов.

| Scope | Кто | Что |
|-------|-----|-----|
| `public` | без сессии | health, вход, манифест, чужой MP3-эфир |
| `user` | вошедший аккаунт | пароль, свои профили, свои токены устройств |
| `profile` | активный профиль слушателя | каталог, радио, вкус, плейлисты, своя статистика |
| `admin` | администратор установки | библиотека, задания, настройки, приглашения, учётки |

В режиме одного пароля cookie или `Authorization: Bearer <MUSIK_API_TOKEN>` открывают `profile` и `admin`. `MUSIK_AUTH_DISABLED=1` выключает проверку и не предназначен для публичного адреса. Логин: не больше 5 попыток в минуту с одного IP.

Режим аккаунтов (`MUSIK_MULTI_USER=1`, HTTPS `MUSIK_PUBLIC_BASE_URL`) не принимает общий пароль, общий API-токен и `MUSIK_AUTH_DISABLED`. Изменяющие запросы из браузера несут cookie, `X-CSRF-Token` и тот же `Origin`, что публичный URL. Cookie и `Authorization` вместе — `400 credential_conflict`. Токен устройства ходит только в `profile`, плюс `POST /api/jobs/mix_pack` и `GET /api/jobs/{id}` своего задания. Чужой `session_id` — `404`.

## public

| Метод | Путь | Что делает |
|-------|------|------------|
| GET | `/api/health` | `{ok, version, api_version, auth}`; с авторизацией ещё `tracks` и `dim` |
| GET | `/api/themes` | встроенные темы и пакеты из каталога тем |
| GET | `/api/openapi.json` | эта спецификация |
| GET | `/api/auth/me` | без сессии и для токена устройства: `{ok, auth_enabled}`; неверный Bearer здесь `200` и `ok:false`. Браузерная сессия аккаунта: пользователь, роли, профили |
| POST | `/api/auth/login` | один пароль: `{password}` → cookie ~14 дней. Аккаунты: `{username, password}` |
| POST | `/api/auth/register` | `{invitation, username, password}` — новый локальный аккаунт и сразу вход. Имя 1–64 символа, пароль 8–256. В режиме одного пароля маршрута нет: `404` |
| POST | `/api/auth/token` | телефон. Аккаунты: `{username, password, device_name, profile_id?}` → токен устройства на 180 дней. Один пароль: `{password}` → `MUSIK_API_TOKEN` |
| POST | `/api/auth/logout` | сброс cookie. У вошедшего аккаунта нужен CSRF |
| GET | `/api/auth/oidc/default/start` | старт OIDC, Authorization Code + PKCE |
| GET | `/api/auth/oidc/default/callback` | ответ провайдера → серверная сессия |
| GET | `/listen/{token}` | непрерывный MP3. Принимается и `/listen/{token}.mp3`. Слушатель не пишет вкус и статистику владельца ссылки |
| GET | `/manifest.webmanifest` | манифест PWA |

## user

Только сессия аккаунта, не токен устройства.

| Метод | Путь | Что делает |
|-------|------|------------|
| POST | `/api/account/password` | `{current, new}` — смена пароля текущего локального аккаунта |
| POST | `/api/auth/oidc/default/link` | начать привязку другого OIDC-входа |
| GET | `/api/profiles` | профили этого пользователя |
| POST | `/api/profiles` | `{name}` — новый профиль |
| PATCH | `/api/profiles/{profile_id}` | переименовать свой профиль |
| DELETE | `/api/profiles/{profile_id}` | мягко удалить свой профиль, если он не последний |
| POST | `/api/profiles/{profile_id}/activate` | сделать профиль активным в этой сессии |
| GET | `/api/account/device-tokens` | метаданные токенов; секрета в ответе нет |
| POST | `/api/account/device-tokens` | `{name, profile_id?}` — секрет показывается один раз |
| DELETE | `/api/account/device-tokens/{id}` | отозвать свой токен |
| POST | `/api/account/device-tokens/{id}/replace` | отозвать и выпустить новый секрет на тот же профиль |

## profile

### Каталог и файлы

| Метод | Путь | Что делает |
|-------|------|------------|
| GET | `/api/library` | плоский список. `?artist=` `?album=` `?limit=` (потолок 2000). У строки есть `plays`, `early_skips`, `last_played_at`. Сортировку «чаще / давно не играло / ни разу» делает интерфейс |
| GET | `/api/artists` | `{artists, count}`. `?limit=` до 500 |
| GET | `/api/albums` | `{albums, count}`. `?limit=` до 500 |
| GET | `/api/tracks/{id}` | трек и `passport`. Нет трека — `404` |
| GET | `/api/tracks/{id}/lyrics` | текст, если он уже лежит в базе |
| GET | `/api/stream/{id}` | файл, с `Range`. `?q=mobile\|aac\|mp3` или `?fmt=` — мобильный транскод |
| GET | `/api/artwork/{id}` | JPEG 96/256/640 (`?w=`, по умолчанию 640). `?full=1` — оригинал |
| GET | `/api/artist-photos` | имя артиста → URL фото |
| GET | `/api/artist-photos/{id}` | JPEG. `?w=96\|256\|640`, `?full=1` — оригинал |
| GET | `/api/similar/{id}` | 10 ближайших по косинусу |
| GET | `/api/similar/artists` | похожие артисты |
| GET | `/api/similar/albums` | похожие альбомы |

Строка библиотеки в интерфейсе: число `plays`; «ни разу», если их нет; «часто бросаешь», если запусков не меньше трёх и ранних скипов не меньше половины.

### Паспорт трека

`passport` есть только у `GET /api/tracks/{id}`. Это один запрос по id: файл, `features`, строка `track_stats` этого профиля и `track_preferences`. Поля пропадают, если значения нет.

| Поле | Смысл |
|------|--------|
| `plays`, `finishes`, `early_skips` | запуски, дослушивания, ранние скипы |
| `last_played_at` | последний запуск |
| `rating` | `like` или `dislike`. Нейтральная оценка в ответ не входит |
| `year`, `duration`, `genres` | год, длительность, жанры файла |
| `lufs`, `bpm`, `key`, `mode` | измеренные признаки. `mode` — `major` или `minor` |
| `format`, `bitrate`, `sample_rate`, `channels` | контейнер и параметры файла |

Отдельной шкалы звёзд нет: человеку видны лайк, дизлайк и доля дослушиваний.

### Сессия и радио

`session_id` приходит из старта радио, `/api/play`, `/api/session/start` или микса. Сессии лежат в базе и переживают перезапуск плеера. `GET /api/now` и прыжки принимают id в query, теле `session_id` или заголовке `X-Session-Id`.

| Метод | Путь | Что делает |
|-------|------|------------|
| POST | `/api/radio/start` | радио. Тело ниже |
| POST | `/api/session/start` | `{seed_track_id?}`. Режим `session`: без радио-исключений и без якоря |
| POST | `/api/session/jump` | `{session_id, index? \| track_id}` в фиксированном списке |
| POST | `/api/session/back` | предыдущий трек списка или радио |
| GET | `/api/now` | current, queue, имя, режим. `?session_id=` |
| POST | `/api/play` | фиксированный список: `{track_id \| track_ids \| artist \| album, start_index?, start_track_id?, name?}` |
| GET | `/api/playback/state` | где остановились: сессия, трек, позиция |
| PUT | `/api/playback/state` | записать позицию с устройства, которое сейчас играет |
| POST | `/api/events` | события прослушивания |

`POST /api/radio/start` зовёт тот же `Start("radio", seed)`, не второй движок. Поля:

| Поле | Смысл |
|------|--------|
| `seed_track_id` | якорь-трек. Он становится текущим, если его не закрыло жёсткое правило |
| `seed_artist` | якорь-артист, вектор — центроид его треков |
| `seed_album` | якорь-альбом. Если задан альбом, артист сам по себе якорем не становится |
| `station` | сейчас только `forgotten` |
| `proximity` | `closer` или `wider` — один шаг на уже открытой сессии |
| `session_id` | нужен вместе с `proximity`, чтобы не открывать новую сессию |
| `context_ids` | включить контексты на старте |
| `transition_profile` | профиль переходов, если это новый старт, а не подстройка |

Якорь в ответе — `anchor`: `kind` (`track`, `artist`, `album`, `forgotten`), `track_id`, `artist`, `album`, `label`, `proximity` (`near`, `close`, `wide`). Пока близость не `wide`, `name` равен «радио от: …». На `wide` имя снова «радио», но якорь в сессии остаётся, и «ближе» может вернуть его в смесь. Обычный старт без семени — `anchor: null`.

В ответах с состоянием радио поле `personal_radio` имеет тип boolean. Значение `true` означает обычное персональное радио. Клиент может заранее скачать следующие треки, а при пропуске запускает трек из `next` ответа `POST /api/events`.

У персонального радио есть необязательное поле `radio_mood` со значением `energy` или `calm`. Оно описывает последнюю подборку, исчезает при слабом сигнале и не заменяет ручной пресет. Клиент может игнорировать необязательную служебную отметку `play_intent` в элементе очереди. Сервер определяет способ выбора сам. При ручном выборе передавайте `track_id`, `start_track_id`, явный `start_index` или переход к песне через jump. При запуске списка целиком не указывайте позицию.

Для одного начавшегося воспроизведения `listened_sec` на завершении учитывает наибольшее подтверждённое время `progress` той же сессии, песни и `impression_id` в текущем профиле. Длина трека ограничивает результат. Перемотка не увеличивает подтверждённое время. При известной длительности и переданном счётчике дослушивание требует не менее 80% трека, даже если клиент прислал `reason=completed`. Старый клиент без счётчика по-прежнему может передавать `position_sec` и признак завершения.

Старт — `near` (якорь и вкус поровну). «Ближе» с `wide` даёт `near`, с `near` — `close` (якорь доминирует). «Шире» спускает на шаг и на `wide` оставляет обычный вкус. Подстройка случается, только если `session_id` указывает на радио, у которого якорь уже есть. Иначе открывается новая сессия.

`next_source` — ключ источника первого трека очереди. Тот же ключ лежит в `source` у current и элементов queue, рядом с `request_id` и `impression_id`. Интерфейс переводит ключи так:

| `source` | Подпись |
|----------|---------|
| `exploit` | похоже на тебя |
| `transition` | часто после этой |
| `explore`, `explore_adjacent` | чуть в сторону |
| `resurface` | давно не звучало |
| `new_in_library` | новое в библиотеке |
| `wildcard` | для разнообразия |
| `manual` | ты выбрал |
| `radio_start` | старт радио |
| `refill` | добор очереди |

Станция `forgotten` якорится на треки с не меньше чем тремя дослушиваниями и последним запуском старше 60 дней. Если таких нет — `409`, код `empty_station`. Жёсткий block и cooldown не обходятся: ключ правила исключает цель, фильтр остаётся в `BuildCore`.

`POST /api/playlists/{id}/radio` стартует радио от первого трека плейлиста, то есть с якорем-треком. Отдельных методов «ещё такое» и «сохранить станцию» нет.

Очередь — одно ядро: кандидаты, признаки, оценка, выбор. Доля нового сначала статическая. Thompson sampling включается после минимума разрешённых исходов на источник и остаётся внутри границ `explore_lo` / `explore_hi`.

Зрелость: `discovering`, пока положительных сигналов меньше `MUSIK_PROFILE_FORMING_AT` (по умолчанию 3); `forming` — до `MUSIK_PROFILE_READY_AT` (по умолчанию 8); дальше `ready`.

### События

```json
{
  "type": "track_start|progress|track_end|playback_error|skip|like|dislike",
  "event_id": "стабильный id повтора, можно не присылать",
  "impression_id": "32 hex из current или queue",
  "client_id": "id браузера",
  "device_id": "имя устройства",
  "track_id": 83,
  "session_id": "...",
  "position_sec": 12.5,
  "duration_sec": 240,
  "listened_sec": 12.5,
  "reason": "completed|repeat|skipped|next"
}
```

Обязательны `type`, `track_id`, `session_id`. Новый клиент повторяет тот же `event_id` и возвращает `impression_id`. Клиент без них получает id от сервера; для старого события ищется единственный pending impression пары `(session_id, track_id)`. Несколько подходящих — `409 ambiguous_impression`. Повтор start, end или skip не двигает impression и `track_stats`. Лайк и дизлайк пишутся в `track_preferences` и кормят вкус. Ответ skip и track_end: `{ok, next, queue, maturity, signed_weight, session_id, …}`.

При `current.playback_v2=true` или `next.playback_v2=true` доступны два варианта завершения. Передавай ID текущего показа и новый event_id. При повторной отправке сохраняй оба ID.

- События воспроизведения для вытесненного показа игнорируются. Ответ может содержать `ignored: true` и `reason: "stale_playback"`. Запуск ещё не сыгранного показа из очереди радио допускается.
- Если завершение пришло до `track_start`, связанный показ закрывается как abandoned без обучения. Запрос Repeat по-прежнему возвращает новый показ того же трека, а skip и обычный конец переходят к следующему.
- `track_end` с `reason=repeat` закрывает прослушивание по фактически прослушанной доле и возвращает в `next` тот же трек с новым серверным impression_id. Позиция списка и очередь сохраняются. Следующий запуск требует нового track_start.
- `playback_error` передаёт фактические секунды, закрывает показ как abandoned и возвращает следующий трек без сигнала вкуса. Ответ имеет форму track_end. Без признака поддержки эти варианты не отправляй.

Для фиксированного списка /api/session/jump принимает абсолютный index из position без track_id. Если передать оба поля, приоритет имеет первое совпадение track_id. В радио выбирай track_id из очереди.

### Полка, избранное, рекомендации

Полка — только виды из `player/internal/playback/mixes.json`: `for_you`, `daily`, `favorites`, `later`, `new_releases`, `weekly` и `weekday_mon` … `weekday_sun`.

| Метод | Путь | Что делает |
|-------|------|------------|
| GET | `/api/mixes` | полка |
| POST | `/api/mixes/{kind}/play` | играть этот вид, включая дневной микс |
| GET | `/api/later` | «потом» |
| POST | `/api/later` | `{track_id}` |
| DELETE | `/api/later` | `{track_id}` |
| GET | `/api/censored-tracks` | Общий список для всех авторизованных пользователей, новые отметки первыми. Ответ `{tracks: [{track_id, artist, title}]}` |
| POST | `/api/censored-tracks` | `{track_id}` добавляет отметку без дублей. Ответ `{ok: true}`, для отсутствующего в каталоге трека — 404 |
| DELETE | `/api/censored-tracks` | `{track_id}` удаляет отметку. Ответ `{ok: true, removed}`, где `removed` показывает, была ли отметка |

Worker подбирает до трёх версий для помеченного трека. Прослушивание кандидатов и управление заменами доступны администратору общей библиотеки, в том числе с токеном устройства, принадлежащим администратору. В режиме общего пароля действует существующая авторизация.

| Метод | Путь | Результат |
|---|---|---|
| GET | `/api/track-replacements` | `{tracks: [...]}`, сначала версии на проверке |
| GET | `/api/track-replacements/{id}` | Запись с полями `track_id`, `artist`, `title`, `duration`, `status`, `revision`, `candidates` и необязательным `selected` |
| POST | `/api/track-replacements/{id}` | `{action, revision, candidate_id?}`. Действия `approve`, `reject`, `retry_search`, `retry_apply`. Идентификатор кандидата требуется для `approve` и `retry_apply`. Ответ `{ok: true}`, устаревшая ревизия или состояние дают 409 |
| POST | `/api/track-replacements/{id}` | `{action:"search", revision, query}` возвращает `{results:[{video_id,title,channel,duration}]}`. Ручной поиск YouTube рассматривает первые 30 результатов в пределах ±30 секунд от трека |
| POST | `/api/track-replacements/{id}` | `{action:"add_candidate", revision, video_id}` загружает запись для сравнения и возвращает `{ok:true}`. При успехе перечитайте запись с новой ревизией. Первый кандидат выбран вручную, сохраняются до двух прежних вариантов на проверке. Дубликат или неподходящая длительность дают 422. Для замены по-прежнему требуется `approve` |
| GET | `/api/track-replacements/{id}/preview/{revision}/{candidate}` | AAC в MP4 с поддержкой Range для кандидата на проверке. Ответ не кешируется |

Состояния очереди `queued`, `searching`, `review`, `not_found`, `search_failed`, `rejected`, `applying`, `apply_failed` и `replaced`. Кандидат содержит `id`, `title`, `source`, `format` и `duration` в секундах, опционально `channel` и `video_id`. Состояние `applying` означает, что подтверждение принято и worker выполняет замену. При успехе сохраняются путь и идентификатор трека, а старая версия хранится в каталоге данных worker.
| GET | `/api/favorites` | треки, артисты, альбомы |
| POST | `/api/favorites` | добавить. `{type: track\|artist\|album, track_id?, artist?, album?}` |
| DELETE | `/api/favorites` | убрать, то же тело |
| POST | `/api/favorites/toggle` | переключить |
| GET | `/api/favorites/status` | `?type=track\|artist\|album` и id или имя → `{favorited}` |
| GET | `/api/recommend/seed` | `?type=` и `track_id`, `artist` или `album` — похожие треки |
| GET | `/api/recommend/favorites` | микс по любимым трекам, артистам и альбомам. Лайкнутое вне топа похожих тоже может попасть. Ответ: `tracks`, `artists`, `albums`, `based_on`, `explanation`; пустое избранное — `empty: true` и `hint` |
| GET | `/api/discover/albums` | подсказки новых альбомов |
| GET | `/api/discover/morning?date=YYYY-MM-DD` | profile. Сегодня (по умолчанию) и 29 предыдущих дней по Москве. Возвращает `{date, tracks}` с доступными в индексе файлами, впервые добавленными с 00:00 до 12:00 (исключая полдень), в порядке добавления. У трека есть `plays` текущего профиля. 400 при неверной дате. |
| GET | `/api/discover/resurfaced` | давно не открытый каталог |

### Плейлисты и метки

Умный плейлист — тот же `POST /api/playlists` с `type: smart` и `rule_json`. Нового вида полки нет. Правило, `schema_version: 1`:

- поля: `tag`, `artist`, `album`, `liked`, `plays`, `last_played`, `year`, `bpm`, `lufs`, `duration`;
- операции: `eq`, `neq`, `in`, `not_in`, `gt`, `gte`, `lt`, `lte`, `between`, `older_than_days`, `newer_than_days`;
- сортировка: `plays`, `plays_desc`, `last_played`, `year_desc`, `bpm`.

Интерфейс создаёт два таких правила. «Часто слушаю»: `plays >= 3`, сортировка `plays_desc`. «Забытое»: `last_played` старше 60 дней и `plays >= 1`, сортировка `last_played`. Это не станция `forgotten`: та смотрит на дослушивания, а не на число запусков.

| Метод | Путь | Что делает |
|-------|------|------------|
| GET | `/api/playlists` | свои и умные. `?type=` через запятую, `?all=1` — с архивными |
| POST | `/api/playlists` | создать. Для умного — `rule_json` |
| GET | `/api/playlists/{id}` | один плейлист |
| PATCH | `/api/playlists/{id}` | имя, правило и прочие правки |
| DELETE | `/api/playlists/{id}` | в архив. `?hard=1` удаляет |
| POST | `/api/playlists/import` | M3U или JSON. Путь на сервере не принимается |
| POST | `/api/playlists/preview` | `{rule_json}` — какие id выйдут, без записи |
| POST | `/api/playlists/from-favorites` | скопировать избранное в новый плейлист |
| POST | `/api/playlists/from-later` | то же для «потом» |
| POST | `/api/playlists/{id}/tracks` | добавить трек |
| DELETE | `/api/playlists/{id}/tracks/{item_id}` | убрать пункт |
| POST | `/api/playlists/{id}/reorder` | новый порядок |
| POST | `/api/playlists/{id}/duplicate` | копия |
| POST | `/api/playlists/{id}/from-queue` | дописать текущую очередь. `{session_id}` |
| POST | `/api/playlists/{id}/play` | играть с позиции |
| POST | `/api/playlists/{id}/radio` | радио от первого трека |
| GET | `/api/playlists/{id}/export` | JSON, или M3U при `?format=m3u` |
| GET | `/api/tags` | свои метки |
| POST | `/api/tags` | создать метку |
| POST | `/api/tags/{id}/tracks` | повесить метку на трек |
| DELETE | `/api/tags/{id}/tracks` | снять метку |

### Вкус, правила, статистика

| Метод | Путь | Что делает |
|-------|------|------------|
| GET | `/api/status` | число треков, зрелость, режим, сессия, explore, `db_backend` (`sqlite` или `postgresql`) |
| GET | `/api/profile` | снимок вкуса: зрелость, сигналы, топ артистов и кластеров, границы explore, `auto_mood` и `adaptive_rotation` (boolean, по умолчанию включены). Только чтение |
| PUT | `/api/profile/explore` | Необязательные `explore_lo`, `explore_hi`, `auto_mood`, `adaptive_rotation`, `reset_mood`. Последние три имеют тип boolean. Ответ включает текущие настройки. Сброс и отключение настроения отсекают старые сигналы для автоподбора. Изменения действуют с нового подбора. |
| GET | `/api/contexts` | контексты `mood`, `place`, `activity`. `?all=1` — с архивными |
| POST | `/api/contexts` | `{kind, name, icon?, influence?, learning_enabled?, seeds?}` |
| GET | `/api/contexts/{id}` | один контекст |
| PATCH | `/api/contexts/{id}` | правка |
| DELETE | `/api/contexts/{id}` | в архив |
| POST | `/api/contexts/{id}/activate` | включить в сессии |
| POST | `/api/contexts/{id}/deactivate` | выключить |
| POST | `/api/session/contexts` | заменить активный набор контекстов сессии |
| GET | `/api/rules` | `block`, `downrank`, `cooldown`. `?all=1` — с архивными |
| POST | `/api/rules` | цель `track`, `song`, `artist`, `album`, `genre` или `cluster`. Можно передать `preset`, `track_id`, `artist`, `album` |
| PATCH | `/api/rules/{id}` | правка |
| DELETE | `/api/rules/{id}` | в архив |
| POST | `/api/rules/undo` | вернуть последнее архивное правило |
| POST | `/api/share/track` | Профиль. JSON `{track_id, start}`, начало в целых секундах от 0, по умолчанию 0. Возвращает `{url, expires_at}`. Любой с этой ссылкой получает доступ на 30 дней. Для Telegram задайте внешний HTTPS-адрес `MUSIK_PUBLIC_BASE_URL` и откройте путь `/open/preview/` |
| GET | `/api/share/track/{id}/waveform` | Профиль. 120 амплитуд от 0 до 1 для треков до 30 минут. При недоступности используйте ползунок |
| GET | `/open/preview/{token}` | Публичная HTML-карточка. На телефоне приоритет у приложения. См. [настройку прямых ссылок](TRACK_LINKS.md). Прослушивание не меняет историю и вкус. Нужен FFmpeg при создании. Снимки в `track-shares` внутри каталога данных очищаются при создании новых ссылок |
| GET | `/open/preview/{token}/{asset}` | Публичные `cover.jpg` при наличии и `clip.mp3` до 30 секунд с Range. Истёкшие и неизвестные ссылки возвращают 404 |
| POST | `/api/share/radio` | `{url, token}` — ссылка `/listen/<token>.mp3` |
| GET | `/api/share/radio` | ссылки профиля. `?all=1` — с отозванными |
| DELETE | `/api/share/radio/{token}` | отозвать |
| GET | `/api/metrics/weekly` | семь дней. Поле `listening`: `listened_sec`, `plays`, `finishes`, `finish_rate`, `top_tracks`, `top_artists`. Экран профиля читает его. Рядом в том же ответе лежат служебные срезы исходов |
| GET | `/api/metrics/listening` | `on_this_day` (тот же календарный день прошлых лет) и `year` (этот год: время, доля дослушиваний, топы) |
| GET | `/api/metrics/recommendations` | 90 дней исходов, latency p50/p95/p99, последняя политика, недавние запросы, прогоны обучения, состояние explore. На экран недели не выводится |

Лимит одновременных слушателей шары — `MUSIK_SHARE_MAX_LISTENERS` (по умолчанию 4). Абсолютный URL берётся из `MUSIK_PUBLIC_BASE_URL`.

## Сервисы профиля

Все четыре маршрута имеют scope `profile`. Нужны режим аккаунтов и уникальная запись Musik Extras с действующим токеном устройства этого профиля. Ответы не кешируются. Профиль выбирается только по сессии или Bearer. Для браузера действует обычный CSRF. Привязка по имени или Telegram ID не используется.

- `GET /api/services/profile` возвращает `profile_id` только устройству. Extras сверяет его со своим токеном.
- `GET /api/services/yandex` возвращает `linked`, `revision`, `daily`, `tracks`, `history`. При подключении доступны маска аккаунта, время сверки, признаки `can_upload` и `has_source`. При утрате доступа присутствует `issue`. Первый запрос читает список, последующие сверяют сохранённый список с каталогом, квитанциями импортёра и заданиями music-slskd. Внешний `id` всегда строка, включая UUID. Локальный `track_id` может быть null. Необязательные `download_state`, `download_error`, `download_attempts` описывают отдельное задание скачивания: `queued`, `downloading`, `retry_wait`, `downloaded` (атомарно передано importer), `failed` или `in_library` (подтверждено каталогом).
- `POST /api/services/yandex` принимает `action` и `revision` последнего ответа. Действия `connect` (только поле `token` с вручную предоставленным токеном через HTTPS), `disconnect`, `sync`, `daily` (поле `enabled`), `download` (поставить отсутствующие лайки в общий music-slskd), `import` (папка собственных файлов), `favorites` (добавить найденные, только отсутствующие лайки), `playlists` и `morning`. Ответ как у GET, после добавления в любимое есть `added`, после постановки — `queued` с числом новых или перезапущенных заданий. Повтор `download` после обрыва использует стабильный ID и не создаёт дубликат; повтор для `failed` сбрасывает попытки. Секреты не возвращаются и не записываются в задания.
- `playlists` обновляет словарь `playlists` с номерами и названиями собственных плейлистов. `morning` сохраняет одноимённый объект с `enabled`, `days` (1–7, понедельник–воскресенье) и `limits` (1–100 треков на источник, до 20 источников). Поле `time` в ответе всегда содержит общее время ЧЧ:ММ в зоне `timezone` сервера. Время из старого профиля или запроса клиента заменяется общим. Ключи лимитов — `wave`, `premiere` и строковые номера из `playlists`. При сохранении передавайте полученную `morning.version`. Если план уже изменён в Telegram или приложении, сервер вернёт 409. Старые клиенты могут пропустить версию. Пока `morning_configured=false`, действует стандартная очередь Discovery. Поле `source_counts` отражает число отсутствующих записей по исходным спискам после удаления повторов. Каждый источник попадает в `missing` напрямую в пределах своей квоты, независимо от короткого ранжированного списка Discovery; затем записи разных профилей объединяются. «Любимое» загружается отдельно через `sync` и `download`. Ручной `import` обновляет список перед сверкой файлов. `morning_day` и `last_queued` показывают дату сверки и число выбранных треков перед объединением профилей. `failed_sources` перечисляет ключи недоступных источников. В истории ручного импорта `source` хранит название источника на момент импорта.
- `POST /api/services/yandex/files` принимает один файл в теле `application/octet-stream` с известной длиной от 1 байта до 64 МиБ, `X-Musik-Revision` и `X-Musik-Format` из mp3, flac, m4a, opus, ogg, wav. Разрешение на импорт выдаёт владелец сервера в Extras отдельно для каждого пользователя. При совпадении с отсутствующим треком ответ `{"queued":true}` означает передачу импортёру. История пополняется после успешной обработки. Административный маршрут прямой загрузки не меняется.

При смене привязки сервер отвечает 409, запросите состояние заново. Ошибки 400, 413, 415 и 422 означают неверный запрос, размер, формат или невозможность действия. Коды 502/503 означают сбой или недоступность интеграции. Режим общего пароля не поддерживается.

## admin

Токен устройства сюда не входит, кроме двух исключений у заданий.

| Метод | Путь | Что делает |
|-------|------|------------|
| POST | `/api/admin/invitations` | приглашение. Секрет в ответе один раз |
| GET | `/api/admin/invitations` | список без секретов |
| GET | `/api/admin/invitations/{id}` | одно приглашение, без секрета |
| DELETE | `/api/admin/invitations/{id}` | отозвать неиспользованное |
| GET | `/api/admin/users` | учётки и статусы |
| PATCH | `/api/admin/users/{id}` | статус или роль администратора |
| POST | `/api/reload` | перечитать индекс. Воркер с loopback проходит без сессии; иначе нужен admin или Bearer. Ответ `{ok, tracks}` |
| GET | `/api/settings` | сохранённый `.env` и то, с чем процесс сейчас слушает: адрес, публичный URL, папка музыки |
| PUT | `/api/settings` | записать адрес, публичный URL и библиотеку в `.env`. Применяется после перезапуска |
| GET | `/api/settings/dirs` | подпапки `?path=` для выбора папки. Пустой path — корни дисков |
| GET | `/api/settings/external-ip` | внешний IP (кэш 10 минут). `?refresh=1` спрашивает снова |
| GET | `/api/settings/qr` | SVG. Обязателен `?url=` — публичный адрес. В код входит `musik://connect?url=…&token=…` |
| POST | `/api/settings/restart` | перезапуск воркера и плеера с записанными настройками |
| POST | `/api/library/upload` | multipart: `file` и `path` внутри библиотеки |
| POST | `/api/library/rescan` | поставить `full_rescan`. В ответе одинаковые `id` и `job_id` |
| GET | `/api/jobs` | список. `?status=` |
| GET | `/api/jobs/{id}` | одно задание. Токен устройства может прочитать своё |
| POST | `/api/jobs/{kind}` | `scan`, `embed`, `clusters`, `daily`, `album_tips`, `full_rescan`, `mix_pack`, `train_ranker`. Токен устройства может поставить только `mix_pack`. В ответе одинаковые `id` и `job_id` |

Переменные окружения — в [CONFIG.md](CONFIG.md). Установка — в [DEPLOY.md](DEPLOY.md).

### Итоги года

`GET /api/year-recap/availability` возвращает `available` и `year`. В режиме
аккаунтов до публикации доступ есть только у владельца предпросмотра.
Закрытые итоги и недоступные треки возвращают 404.

`GET /api/year-recap` сохраняет `year`, `stats` и `artist_track`.
Дополнительное поле `story` относится к активному профилю. Рейтинги и истории
учитывают прослушивания от 30 секунд и завершённые короткие треки.
Время и число запусков в `stats` включают также короткие запуски.
Исключение `MUSIK_RECAP_2026_EXCLUSION` действует на обе выборки.
Границы года заданы в UTC, даты и часы карточек соответствуют Москве.

- `first`, `first_at` (YYYY-MM-DD HH:mm), `plays`, `tracks`, `artists`, `singles` описывают первый трек, число прослушиваний, разных треков, исполнителей и треков с одним прослушиванием.
- `days` содержит даты YYYY-MM-DD. `streak` и `streak_end` задают самую длинную серию. `hours` содержит 24 счётчика с полуночи. `best_day`, `day_seconds`, `day_plays`, `day_track` описывают день с наибольшим временем музыки.
- `tempo` — медиана BPM или 0 при недостатке данных. `minor_percent` учитывает известные лады. `genres` содержит до трёх жанров, `genre_count` — число разных жанровых тегов после нормализации. `typical` и `surprise` используют близость аудиоэмбеддингов.
- `second_chance` и `skips` описывают пропуски до полного прослушивания и добавления в избранное. `companion` и `visits` показывают повторения по разным дням. `discoveries` и `radio` дают число открытий через радио и до шести примеров из избранного.
- `album`, `album_artist`, `album_plays`, `album_tracks`, `album_track` описывают альбом с несколькими прослушанными треками. `months` содержит записи `{month, plays, track}` о лидерах месяцев.
- Объекты треков имеют форму `{track_id, title, artist, count}`. При недостатке данных карточки пропускаются. Единственная общая часть `together` доступна при наличии минимум трёх аккаунтов с прослушиваниями. Она содержит дату первого учтённого прослушивания `since`, количество прослушиваний `plays`, полные часы `hours` и число разных треков `tracks` за всю историю до конца года.

`GET /api/year-recap/clips/{id}` возвращает `{audio}` с MP3 в base64 для
треков из итогов профиля. По умолчанию фрагмент длится до 16 секунд.
Параметр `mix=1` выбирает фрагмент до 60 секунд с нормализацией громкости
для плавного перехода на устройстве.

### Personal listening statistics

`GET /api/metrics/listening/summary` returns `{year, weekly, yearly}` for the active
profile. Weekly covers the last seven days; yearly starts January 1 UTC. Each
period contains `listened_seconds`, `plays`, `finish_rate` (0–1), five top
`tracks` (`track_id`, `title`, `artist`, `count`) and eight top `artists`
(`artist`, `count`). Manual and radio playback count; share listening does not.
Cumulative progress and the final event count once per play. Legacy history is
split on `track_start`. Empty history returns zero totals and empty lists.
