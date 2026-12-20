# ДЗ №4. Управление трафиком, доставка и наблюдаемость

## Управление трафиком

Использую общий чарт из ДЗ №3, в который добавила [настройки Istio](../deploy/mobile-bank/templates/istio.yaml). Сервисы и значения таймаутов и повторов описаны в [values.yaml](../deploy/mobile-bank/values.yaml), а адреса приложений и имена TLS-секретов отличаются в dev и prod

Входной шлюз выбирается по меткам `app: istio-ingressgateway` и `istio: ingressgateway`. Они явно заданы при установке чарта шлюза в [istio.tf](../infra/platform/istio.tf). Для внешних запросов используется HTTPS на 443 порту, TLS-сертификаты должны быть заранее доступны в пространстве имён `istio-ingress`

В ДЗ №2 внешний API описан в OpenAPI, а внутренний в proto-файлах. В ДЗ №3 у приложений уже был HTTP-порт 8080. Дальше исхожу из того, что по этому порту приложения принимают соответствующие операции REST API, а на 9090 принимают внутренние gRPC-вызовы. Для этого в чарте добавлен отдельный именованный порт `grpc` у пяти сервисов, для которых есть proto-файлы. В репозитории есть контракты и конфигурация развёртывания, поэтому соответствие реализации образов этим портам и контрактам при локальных проверках не проверяется

### MAPPING

Значения взяла из CONTRACTS и BUDGET из ДЗ №2. Для каждой связи в таблице указано полное число попыток, поэтому при двух попытках в Istio нужно задать один повтор

| Связь | Операция и идемпотентность | Бюджет, таймаут попытки, число попыток и пауза | Ресурс и маршрут VirtualService | timeout | retries |
|---|---|---|---|---|---|
| 8 | `validateToken`, `getSigningKeys`, да | S1–S2: 80 мс, S3–S4: 100 мс, 35 мс × 2 + 10 мс | `identity-service-mesh / validate-token-and-keys` | 80ms | attempts: 1, perTryTimeout: 35ms, retryOn: 503,504,connect-failure,reset, backoff: 10ms |
| 9a | `ListAccounts`, `GetTransfer`, да | 500 мс, 500 мс × 1 | `core-banking-service-mesh / read-accounts-transfer` и `bank-ingress / list-accounts, get-transfer` | 500ms | attempts: 0 |
| 9b | `CreateTransfer`, да по ключу | 1 700 мс, 1 700 мс × 1 | `core-banking-service-mesh / create-transfer` и `bank-ingress / create-transfer` | 1700ms | attempts: 0 |
| 10a | `CreatePayment`, да по ключу | 4 500 мс, 4 500 мс × 1 | `payment-service-mesh / create-payment` и `bank-ingress / create-payment` | 4500ms | attempts: 0 |
| 10b | `GetPayment`, да | 1 000 мс, 450 мс × 2 + 20 мс (допущение по аналогии со связью 33) | `payment-service-mesh / get-payment` и `bank-ingress / get-payment` | 1s | attempts: 1, perTryTimeout: 450ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 11 | `GetOperationHistory`, да | 1 000 мс, 480 мс × 2 + 20 мс | `history-service-mesh / get-history` и `bank-ingress / get-history` | 1s | attempts: 1, perTryTimeout: 480ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 12 | `GetOperation`, да | 1 000 мс, 450 мс × 2 + 20 мс | `support-service-mesh / get-operation` и `bank-ingress / get-operation` | 1s | attempts: 1, perTryTimeout: 450ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 13a | `GetManualReview`, да | 1 000 мс, 400 мс × 2 + 20 мс | `antifraud-service-mesh / get-review` и `bank-ingress / get-review` | 1s | attempts: 1, perTryTimeout: 400ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 13b | `CompleteManualReview`, да по ключу | 1 000 мс, 1 000 мс × 1 | `antifraud-service-mesh / complete-review` и `bank-ingress / complete-review` | 1s | attempts: 0 |
| 14 | `AssessTransfer`, да по ID операции | 350 мс, 150 мс × 2 + 20 мс | `antifraud-service-mesh / assess-transfer` | 350ms | attempts: 1, perTryTimeout: 150ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 15 | `AssessPayment`, да по ID операции | 300 мс, 140 мс × 2 + 20 мс | `antifraud-service-mesh / assess-payment` | 300ms | attempts: 1, perTryTimeout: 140ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 16a | `ReservePaymentFunds`, да по ключу | 500 мс, 500 мс × 1 | `core-banking-service-mesh / reserve-payment` | 500ms | attempts: 0 |
| 16b | `CompletePaymentFunds`, `ReleasePaymentFunds`, да | 500 мс на каждый вызов, 500 мс × 1 | `core-banking-service-mesh / finish-payment` | 500ms | attempts: 0 |
| 32 | `GetTransfer`, да | 1 000 мс, 450 мс × 2 + 20 мс | `core-banking-service-mesh / support-get-transfer` | 1s | attempts: 1, perTryTimeout: 450ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |
| 33 | `GetPayment`, да | 1 000 мс, 450 мс × 2 + 20 мс | `payment-service-mesh / support-get-payment` | 1s | attempts: 1, perTryTimeout: 450ms, retryOn: unavailable,deadline-exceeded, backoff: 20ms |

Для связей 32 и 33 использую `sourceLabels`, так как у запроса от сервиса поддержки бюджет отличается от бюджета обычного запроса клиента. Маршрут для поддержки находится выше общего маршрута. Связь 8 использует ограничение 80 мс во всех сценариях, так как для S3 и S4 это также укладывается в бюджет 100 мс

На входе `bank-ingress` направляет запросы по методу HTTP и пути из OpenAPI. Маршруты `list-accounts`, `create-transfer`, `get-transfer`, `get-history`, `create-payment`, `get-payment`, `get-operation`, `get-review` и `complete-review` используют такой же бюджет на обработку в соответствующем сервисе. Для чтения, где в BUDGET предусмотрен повтор, на HTTP-маршруте заданы `retryOn: 503,504,connect-failure,reset`, а на внутреннем gRPC-маршруте — `retryOn: unavailable,deadline-exceeded`. Остальные параметры повторов у этих маршрутов совпадают. Запрос оплаты и запрос перевода повторно шлюзом не отправляются, хотя операции идемпотентны, потому что на повтор нет времени в бюджете

Внешние клиенты используют один запрос для S1–S4 с общим таймаутом 700 / 1 300 / 2 000 / 5 000 мс соответственно (связь 6), сотрудники — до 2 секунд (связь 7). Вход по связям 4a и 5 — одна попытка до 2 секунд, обновление токена 4b — две попытки по 500 мс с паузой 50 мс на клиенте. Маршрут `bank-ingress / issue-token` обслуживает выдачу и обновление токена без повторов на шлюзе, поскольку обе операции используют один путь /oidc/token

Для остальных связей вне сетки Istio политика остаётся на стороне вызывающего компонента. Код клиентов в проекте отсутствует, поэтому значения для их реализации берутся из BUDGET ДЗ №2:

- 17a и 17b — клиент Redis, 2 попытки по 20 мс с паузой 5 мс
- 18a и 18b — HTTPS-клиент поставщика, при оплате одна попытка до 2 200 мс, повтор и проверка статуса в фоне с тем же ключом
- 19, 21, 23, 25, 27, 29 и 34 — настройки драйверов БД и транзакций в соответствующих сервисах, с ограничениями на чтение и запись из BUDGET. Например, чтение счетов по 21a — две попытки по 150 мс с паузой 10 мс, перевод по 21b — одна попытка до 700 мс, аудит по 34 — одна попытка до 200 мс
- 20, 30 и 31 — HTTPS-клиенты провайдеров, первая попытка 1 000 мс для SMS-кода и 800 мс для уведомлений, дальнейшие повторы в фоне
- 22, 24, 26 и 28 — настройки производителей и потребителей Kafka, ожидается подтверждение `acks=all` до 1 000 мс, задержка потребителя не больше 200 мс

Для внутренних gRPC-вызовов повторы находятся только в Istio, повторы на стороне gRPC-клиента должны быть отключены. Общий дедлайн ограничивает и время первой попытки, и повторы. При вложенных вызовах сервис передаёт оставшийся дедлайн дочернему вызову. Пауза в Istio — базовый интервал с разбросом, поэтому если в оставшееся время вторая попытка не помещается, запрос всё равно завершится по заданному общему таймауту

В предыдущем дз была версия Istio 1.24.2, в ней ещё нет поля `HTTPRetry.backoff`. Оно появилось в 1.26, поэтому в обоих окружениях использую 1.26.4 ([изменения в Istio 1.26](https://istio.io/latest/news/releases/1.26.x/announcing-1.26/change-notes/)). Ресурсы под прокси из ДЗ №3 не менял

### POOL

Настроила пул соединений для финансового сервиса, так как по связи 9 у него самый большой пик среди бизнес-сервисов (509,26 RPS). В prod у него от 6 до 12 реплик

| Поле в `core-banking-pool` | Значение | Влияние на запросы при нагрузке или отказе |
|---|---|---|
| `trafficPolicy.loadBalancer.simple` | LEAST_REQUEST | Прокси выбирает между экземплярами с учётом количества активных запросов, поэтому медленный экземпляр получает меньше новых запросов |
| `trafficPolicy.connectionPool.tcp.maxConnections` | 100 | Ограничивает число соединений прокси с финансовым сервисом, при перегрузке новые запросы могут быть отклонены |
| `trafficPolicy.connectionPool.http.http2MaxRequests` | 100 | Ограничивает число активных HTTP/2 и gRPC-запросов к сервису через один прокси |
| `trafficPolicy.connectionPool.http.http1MaxPendingRequests` | 100 | Ограничивает накопление ожидающих запросов в пуле |
| `trafficPolicy.outlierDetection.consecutive5xxErrors` | 5 | После пяти последовательных ошибок 5xx прокси может временно исключить экземпляр из балансировки |
| `trafficPolicy.outlierDetection.interval` | 10s | Интервал проверки сбойных экземпляров |
| `trafficPolicy.outlierDetection.baseEjectionTime` | 30s | Первый раз экземпляр исключается на 30 секунд |
| `trafficPolicy.outlierDetection.maxEjectionPercent` | 50 | Ограничивает долю исключаемых экземпляров, в prod сохраняет возможность обслуживать трафик, в dev есть только одна реплика и исключение ограничено этим процентом |

Лимиты действуют на каждый прокси и пул, поэтому при добавлении реплик их не следует считать общим лимитом сервиса

### mTLS

`PeerAuthentication` включает STRICT в пространстве имён приложений в обоих окружениях. Внутренние запросы между прокси и запросы от Istio gateway шифруются средствами Istio. Единственное исключение для приложений — порт метрик 8081, для которого в отдельном `PeerAuthentication` с селектором приложений включён DISABLE. Prometheus сможет получать метрики по HTTP, остальные порты остаются в STRICT

## Доставка через Argo CD

В [deploy/argocd](../deploy/argocd/) описаны по два Application и AppProject для каждого окружения. Один Application доставляет общий Helm-чарт с `values-dev.yaml` или `values-prod.yaml`, другой доставляет конфигурацию мониторинга из `monitoring/dev` или `monitoring/prod` через Kustomize

- dev — ветка `hw4`, синхронизация автоматическая, лишние ресурсы удаляются (`prune: true`), изменения вручную восстанавливаются по Git (`selfHeal: true`). Так можно быстро проверять новые настройки
- prod — ветка `main`, изменение попадает туда после проверки и слияния веток с дз в main. Синхронизация запускается вручную, удаление и исправление отклонений также выполняются при подтверждённой синхронизации, чтобы контролировать изменения банковской системы
- `PruneLast=true` — ресурсы удаляются после успешного применения остальных изменений

Развёртывание ограничено репозиторием `dudukav/mobile_bank`, одним кластером окружения и заданными пространствами имён. Проекты приложений разрешают Deployment, Service, HPA, PDB, ресурсы Istio и создание Namespace. Проекты мониторинга разрешают ServiceMonitor, PodMonitor, PrometheusRule и Telemetry в пространствах имён `monitoring` и `istio-ingress`. Доступ к секретам и другим видам ресурсов через эти проекты не выдаётся

В проде HPA управляет количеством реплик core-banking-service, history-service и notification-service. Для них при рендеринге чарта не задаётся `spec.replicas`. В Application также добавила `ignoreDifferences` для этого поля только у трёх Deployment и `RespectIgnoreDifferences=true`, чтобы синхронизация с Git не сбрасывала число реплик, выбранное HPA. В dev HPA не используется и число реплик берётся из файла значений

Для запуска Argo CD предполагается, что указанные в Application кластеры зарегистрированы под условными адресами, пространства имён мониторинга и шлюза уже созданы платформой, а в Git существует соответствующая ветка

## Сбор метрик

Все манифесты сбора лежат в [monitoring/scrape](../monitoring/scrape/). Приложения отдают метрики отдельно от прокси. ServiceMonitor выбирает Service по двум общим меткам из чарта, а PodMonitor выбирает поды приложений и шлюза в нужных пространствах имён. Kustomize для prod меняет пространство имён источников с `mobile-bank-dev` на `mobile-bank-prod`

### SCRAPE

Во всех строках ServiceMonitor находится в пространстве имён monitoring и выбирает сервисы приложения по меткам `app.kubernetes.io/part-of: mobile-bank` и `app.kubernetes.io/component: application`. PodMonitor прокси выбирает поды по второй из этих меток

| Источник | Вид и имя ресурса | Селектор | Порт | Путь | interval |
|---|---|---|---|---|---|---|
| staff-web, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| identity-service, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| core-banking-service, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| payment-service, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| antifraud-service, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| history-service, приложение и обработчик истории из Kafka | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| notification-service, приложение и обработчик уведомлений из Kafka | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| support-service, приложение | ServiceMonitor bank-applications | part-of: mobile-bank, component: application | metrics (8081) | /actuator/prometheus | 15s |
| Прокси staff-web | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси identity-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси core-banking-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси payment-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси antifraud-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси history-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси notification-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Прокси support-service | PodMonitor bank-sidecars | component: application | http-envoy-prom (15090) | /stats/prometheus | 15s |
| Istio ingress gateway | PodMonitor bank-gateway | app: istio-ingressgateway, istio: ingressgateway | http-envoy-prom (15090) | /stats/prometheus | 15s |

Prometheus Operator выбирает ServiceMonitor, PodMonitor и PrometheusRule по метке `release: prometheus-stack`. Селекторы пространств имён в настройках Prometheus открыты, а внутри самих ресурсов сбора заданы конкретные пространства имён источников

Строгий mTLS не мешает сбору: метрики приложения открыты по исключению на 8081, порт 15090 — отдельный порт статистики самого Envoy, который отдаёт метрики по HTTP. Убрала старый ServiceMonitor из Helm-чарта и старый additionalPodMonitors из values платформы. Объединение метрик Istio и приложения отключено (`enablePrometheusMerge: false`), также убрала аннотации автоматического сбора с подов приложений. Каждый источник собирается одним ресурсом, порт 15020 с объединёнными метриками не опрашивается

Интервал 15 секунд выбран для обоих окружений. Самое короткое окно `rate` в правилах составляет 5 минут, за это время будет примерно 300 / 15 = 20 измерений, что больше необходимых четырёх

## SLI, SLO и алерты

Выбрала S4 — оплату услуг. По ДЗ №1 ожидается 500 000 оплат в сутки, что даёт 15 млн запросов за 30 суток. В ДЗ №2 доступность 99,95% задана для всех S1–S4 вместе, а для расчёта по одному сценарию использую ту же целевую долю

В METRICS ДЗ №2 для шлюза были указаны метрики Envoy. В этом дз вместо них использую `istio_requests_total` и гистограмму `istio_request_duration_milliseconds` самого входного шлюза

В [Telemetry](../monitoring/gateway/telemetry.yaml) завожу метку `scenario` со значением S4 только для POST /api/v1/payments. У остальных запросов значение other, чтобы не создавать много рядов из-за идентификаторов платежей в пути. Результат оплаты и запрос на просмотр его статуса считаются разными запросами. Для отбора метрик шлюза используется `scrape_source="bank-gateway"`, метрики с `reporter="source"` берутся только с этого источника

Для доступности считаю долю запросов без 5xx и таймаута от общего числа, где коды 1xx–4xx считаются хорошими событиями. Нулевой код при отсутствии ответа также попадает в ошибки. Для задержки считаю долю запросов, уложившихся в 5 000 мс, относительно всех измерений в гистограмме. Бакет 5 000 мс есть в стандартном наборе Istio, добавлять его не потребовалось

### SLI

| НФТ из ДЗ №1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог | severity |
|---|---|---|---|---|---|---|---|
| Доступность не меньше 99,95% в месяц | ≥ 99,95% за 30 суток | 0,05% (для S4: 15 млн × 0,0005 = 7 500 запросов, общий бюджет S1–S4 из ДЗ №2 — 187 500) | `bank:s4_availability:ratio30d`, `monitoring/rules/bank-slo.yaml` | — | S4AvailabilityFastBurn | 1 час и 5 минут, > 14,4 | page |
| p99 оплаты ≤ 5 секунд | ≥ 99% за 30 суток | 1%, 15 млн × 0,01 = 150 000 медленных запросов | `bank:s4_latency:ratio30d`, `monitoring/rules/bank-slo.yaml` | le = 5000 мс | S4LatencyFastBurn | 1 час и 5 минут, > 14,4 | page |

При полном отсутствии запросов доля не определяется. В правилах не задаю 100% доступности для пустого окна и не отправляю алерт без данных

### Скорость расходования бюджета

Скорость расходования бюджета = фактическая доля плохих событий / допустимая доля плохих событий

Порог 14,4 взяла для того, чтобы за час при такой скорости расходовалось примерно 2% бюджета за 30 суток: 14,4 × 1 / (30 × 24) = 0,02. Проверка по короткому окну в 5 минут нужна, чтобы понять, что повышенная скорость сохраняется на данный момент

Получаются следующие условия срабатывания:

- для доступности доля плохих событий больше 0,0005 × 14,4 = 0,0072 (0,72%) в обоих окнах
- для задержки доля запросов дольше 5 секунд больше 0,01 × 14,4 = 0,144 (14,4%) в обоих окнах

Для каждого показателя есть два ряда с долей плохих событий за час и за 5 минут. Алерт проверяет оба условия через `and`. В сообщении указаны сценарий, показатель и скорость расходования бюджета, важность `page`

Правила записи и алерты передаются как ресурс [PrometheusRule](../monitoring/rules/bank-slo.yaml), который доставляет Application для мониторинга. Prometheus Operator загружает `spec.groups` выбранного по метке ресурса в конфигурацию Prometheus. Для доставки алертов настроен адрес существующего Alertmanager (`monitoring/alertmanager`, порт web)

### Хранение метрик

В prod увеличила срок хранения с 30 до 35 суток, чтобы полное окно SLO оставалось доступно с запасом. Размер тома из ДЗ №3 оставила 100 ГиБ. Для примерной оценки считаю, что будет 50 000 активных рядов, включая метрики кластера, приложений и прокси, и на измерение потребуется в среднем 2 байта после сжатия

- (35 × 24 × 3 600) / 15 = 201 600 измерений в одном ряду
- 50 000 × 201 600 × 2 = 20,16 ГБ, или примерно 18,78 ГиБ
- даже с двукратным запасом на индексы и другие накладные расходы получается примерно 37,56 ГиБ, ещё 10 ГиБ закладываю на WAL и временные данные

Оценка укладывается в 100 ГиБ. Число рядов пока расчётное, в работающем кластере его нужно сверить с фактическим объёмом TSDB Prometheus. В dev срок хранения остаётся 3 суток, этого достаточно для проверки сбора и алертов, полное 30-дневное окно там не накапливается

## Локальная проверка

Проверки собраны в [scripts/validate.sh](../scripts/validate.sh), запуск из корня репозитория

```bash
./scripts/validate.sh
```

Используемые версии:

- Helm 4.3.1
- Kubernetes и схемы 1.30.0
- kubectl 1.37.1 и Kustomize 5.8.1 (только локальный рендеринг)
- kubeconform 0.6.7
- promtool 3.0.1
- Terraform 1.10.5 и провайдер Helm 2.17.0
- Ruby 2.6.10
- Istio 1.26.4
- kube-prometheus-stack 67.9.0
- схемы Argo CD 2.13.3

Скрипт загружает чарты зафиксированных версий и схемы AppProject и Application из репозитория Argo CD. Для определения CustomResourceDefinition использую OpenAPI v3 из репозитория Kubernetes v1.30.0, так как в стандартном каталоге standalone-схем нет этой рекурсивной схемы. Для Istio и Prometheus Operator схемы берутся из CRD чартов base и kube-prometheus-stack. Из OpenAPI-схем CRD создаются JSON-схемы для kubeconform с проверкой дополнительных полей

Для каждого окружения выполняются helm lint и helm template для приложения, istio-base, istiod, istio-ingressgateway и prometheus-stack с параметрами окружений. Отдельно рендерится мониторинг через kubectl kustomize. Далее манифесты проверяются kubeconform в строгом режиме по схемам Kubernetes и CRD, без пропуска ресурсов с неизвестными схемами. Из PrometheusRule извлекается содержимое spec и проверяется через promtool check rules. У стандартных правил платформы есть несколько записей с одним именем для непересекающихся групп HTTP-кодов API-сервера. Для них дополнительно проверяется синтаксис с параметром `--lint=none`, свои правила проверяются с обычным линтером

В конце повторяются terraform init -backend=false и terraform validate для infra/platform, так как изменила версию Istio и настройки мониторинга. Кластер для проверок не нужен

### Результат проверки

Проверила по пять релизов Helm для dev и prod. kubeconform проверил 337 ресурсов без ошибок и пропусков, promtool успешно проверил все восемь правил S4 в обоих окружениях и синтаксис правил платформы. Terraform init и validate для infra/platform также прошли успешно
