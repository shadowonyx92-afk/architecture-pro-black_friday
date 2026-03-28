# sharding-repl-cache

## Как запустить стенд

Если нужно начать с нуля, удалите старые контейнеры и тома:

```bash
docker compose down -v
```

Поднимите MongoDB и Redis:

```bash
docker compose up -d configsvr shard1_1 shard1_2 shard1_3 shard2_1 shard2_2 shard2_3 mongos redis
```

Проверьте, что контейнеры запустились:

```bash
docker compose ps
```

## Инициализация репликации и шардинга

Запустите скрипт инициализации:

```bash
./scripts/init-sharding.sh
```

Скрипт:

- инициализирует `config_server`;
- инициализирует replica set `shard1` из трёх узлов:
  - `shard1_1:27018`
  - `shard1_2:27028`
  - `shard1_3:27038`
- инициализирует replica set `shard2` из трёх узлов:
  - `shard2_1:27019`
  - `shard2_2:27029`
  - `shard2_3:27039`
- добавляет оба shard replica set в `mongos`;
- включает sharding для базы `somedb`;
- шардирует коллекцию `somedb.helloDoc` по полю `name` с `hashed`-ключом.

## Заполнение тестовыми данными

Загрузите тестовые данные:

```bash
./scripts/mongo-init.sh
```

Скрипт вставляет `1000` документов в коллекцию `somedb.helloDoc` через `mongos`.

## Запуск приложения

Поднимите API:

```bash
docker compose up -d pymongo_api
```

## Проверка MongoDB

Проверка статуса шардирования:

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'sh.status()'
```

Проверка общего количества документов:

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.countDocuments({})'
```

Ожидаемый результат:

```text
1000
```

Проверка распределения данных по шардам:

```bash
docker compose exec -T mongos mongosh --port 27020 --quiet --eval 'db.getSiblingDB("somedb").helloDoc.getShardDistribution()'
```

Пример результата:

```text
Shard shard1 ... docs: 492
Shard shard2 ... docs: 508
Totals ... docs: 1000
```

Проверка replica set для первого шарда:

```bash
docker compose exec -T shard1_1 mongosh --port 27018 --quiet --eval 'rs.status().members.map(m => ({name: m.name, stateStr: m.stateStr}))'
```

Ожидаемо:

- `PRIMARY` может быть на любом из трёх узлов;
- один узел в состоянии `PRIMARY`;
- два узла в состоянии `SECONDARY`.

Проверка replica set для второго шарда:

```bash
docker compose exec -T shard2_1 mongosh --port 27019 --quiet --eval 'rs.status().members.map(m => ({name: m.name, stateStr: m.stateStr}))'
```

Ожидаемо:

- `PRIMARY` может быть на любом из трёх узлов;
- один узел в состоянии `PRIMARY`;
- два узла в состоянии `SECONDARY`.

## Проверка Redis и кеширования

Проверка Redis:

```bash
docker compose exec -T redis redis-cli ping
```

Ожидаемый результат:

```text
PONG
```

Проверка, что приложение видит кеш:

```bash
docker compose exec -T pymongo_api python -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8080/').read().decode())"
```

В ответе должно быть:

```text
"cache_enabled":true
```

Проверка скорости первого и второго запроса к кешируемому эндпоинту:

```bash
docker compose exec -T pymongo_api python -c "import time, urllib.request; t1=time.time(); urllib.request.urlopen('http://127.0.0.1:8080/helloDoc/users').read(); t2=time.time(); urllib.request.urlopen('http://127.0.0.1:8080/helloDoc/users').read(); t3=time.time(); print(f'first={t2-t1:.3f}'); print(f'second={t3-t2:.3f}')"
```

Ожидаемо:

- первый запрос около `1` секунды;
- второй запрос заметно быстрее, обычно меньше `0.1` секунды.

Проверка, что ключ появился в Redis:

```bash
docker compose exec -T redis redis-cli --scan
```

Ожидаемо:

```text
api:cache::...
```

## Используемые внешние порты

Проект использует отдельные внешние порты, чтобы его можно было запускать одновременно с `mongo-sharding` и `mongo-sharding-repl`:

- `configsvr`: `27217 -> 27017`
- `shard1_1`: `27218 -> 27018`
- `shard1_2`: `27228 -> 27028`
- `shard1_3`: `27238 -> 27038`
- `shard2_1`: `27219 -> 27019`
- `shard2_2`: `27229 -> 27029`
- `shard2_3`: `27239 -> 27039`
- `mongos`: `27220 -> 27020`
- `redis`: `26379 -> 6379`
- `pymongo_api`: `8082 -> 8080`
