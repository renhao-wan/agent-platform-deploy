# agent-platform-deploy

AI 助手平台的**部署编排仓库**：集中管理 compose、入口网关（nginx）、监控、证书/ACME 目录约定与服务器发布流程。

应用源码不在本仓库：

| 仓库 | 职责 | 产物 |
|---|---|---|
| `agent-platform` | 后端源码、测试、后端 `Dockerfile` | `agent-platform` 镜像（后端应用） |
| `agent-platform-admin-ui` | 管理后台源码、静态托管 nginx 配置 | `agent-platform-admin-ui` 镜像（纯静态页面服务） |
| `agent-platform-deploy`（本仓库） | compose、gateway 网关配置、监控、证书目录、发布 workflow | 服务器运行文件（无应用镜像） |
| `business-systems` | 业务系统合集，演示环境独立编排与发布 | `meeting-booking` 镜像 + 两个 stub 目录 |

**gateway（基础设施层）** 是唯一公网入口（80/443）：负责 TLS、Basic Auth、TLS 自动切换、静态页面路由到 `admin-ui`、`/api/` 与 `/admin/` 反代到 `agent-platform`，并对 `/api/v1/chat` 关闭代理缓冲保证 SSE 逐条到达。nginx 配置在本仓库 `gateway/nginx/`，既不放前端仓库也不放后端仓库。`agent-platform` 的 8000 与 Actuator 8081 只绑回环；`admin-ui` 只暴露 compose 内网 80，不直接发布宿主机端口。

## 架构

```
GitHub Actions
  ├─ agent-platform-admin-ui：推 v* tag → npm ci + build → 推送 admin_ui 镜像 :<tag> 到 GHCR
  ├─ agent-platform：推 v* tag → mvn test → 推送 platform 镜像 :<tag> 到 GHCR
  ├─ agent-platform-deploy（本仓库）：手动 Run workflow（输入 platform_tag / admin_ui_tag，均为版本 tag）
  │    → rsync compose/gateway/monitoring 到服务器 → 拉取两个镜像 → restart gateway → 探活
  └─ business-systems：独立发布自己的 compose 与 booking 镜像

服务器只保留运行文件，不 clone 任何仓库：
  /opt/idtp/agent-platform/   docker-compose.yml  gateway/nginx/  monitoring/  contracts/
                              deploy/certs/  deploy/acme-webroot/  .env
  /opt/idtp/business-systems/ docker-compose.yml  expense/  repair/
```

飞书机器人门面采用长连接，阶段 0.2 已用 `oapi-sdk-java` 2.8.7 实测长连接 + 卡片回调通过，因此只需平台**出站**访问 `open.feishu.cn:443`，不需要公网回调；若未来改用不支持的 SDK 或形态，再按 ROADMAP 备选方案在 gateway 放行回调路径与 443 入站。

## 1. 服务器初始化

安全组入站只开 22（限定来源 IP）和 80/443（签发与续期 Let's Encrypt 证书必须放通 80；有域名后启用 443）。出站放通 `open.feishu.cn:443`（飞书长连接与 Open API；不需要入站回调时不必暴露额外端口）。

> Docker 发布端口会直接写 iptables，绕过 ufw/firewalld；网络边界必须落在云安全组。

```bash
curl -fsSL https://get.docker.com | sh -s -- --mirror Aliyun
apt install -y rsync
docker compose version

mkdir -p /opt/idtp/agent-platform/deploy/certs /opt/idtp/agent-platform/deploy/acme-webroot
mkdir -p /opt/idtp/business-systems
```

不需要 git，也不需要 Java / Maven / Node / nginx。

## 2. 平台 `.env`

`/opt/idtp/agent-platform/.env`（属主为部署用户或 root，`chmod 600`；发布 workflow 不覆盖也不删除它）：

```bash
sudo chown <部署用户>:<部署用户> /opt/idtp/agent-platform/.env
chmod 600 /opt/idtp/agent-platform/.env
```

模型配置（对话模型的接口地址、模型名、API Key）保存在平台数据库，
启动后在管理后台「模型配置」页面维护，保存即生效，**不需要写入 `.env`**。

```dotenv
JWT_SECRET=...                      # openssl rand -base64 48
BOOKING_SERVICE_KEY=...             # 必填：访问 meeting-booking 的服务级凭证，须与 business-systems/.env 同名变量一致；openssl rand -base64 32
CREDENTIAL_ENCRYPTION_KEY=...       # 必填：openssl rand -base64 32；加密业务系统连接凭证与模型 API Key
# CREDENTIAL_ENCRYPTION_KEY_PREVIOUS= # 可选：密钥轮换期间填上一把，旧密文重加密完成后移除
# 没有域名就留空：gateway 在 80 提供 HTTP；填域名并把证书放进 deploy/certs 后自动启用 HTTPS
TLS_DOMAIN=
# Basic Auth 可选：两个都非空才启用，只拦管理后台页面（API 仍走 Bearer JWT）
# BASIC_AUTH_USER=demo
# BASIC_AUTH_HASH='$apr1$...'       # 单引号！哈希里的 $ 会被 compose 当作变量插值
# 应用镜像由发布 workflow 按输入 tag 注入；也可在这里固定默认值
# APP_IMAGE=ghcr.io/<owner>/agent-platform:<sha>
# ADMIN_UI_IMAGE=ghcr.io/<owner>/agent-platform-admin-ui:<sha>
# 入口网关与平台端口（平台 8000、PostgreSQL 5433 只绑回环，公网只经 gateway）
# HTTP_PORT_BINDING=80:80
# HTTPS_PORT_BINDING=443:443
# APP_PORT_BINDING=127.0.0.1:8000:8000
PG_PORT_BINDING=127.0.0.1:5433:5432
# DB_USERNAME=postgres                # 默认 postgres
DB_PASSWORD=...                      # 必填：生产用强密码（openssl rand -base64 24），compose 用 :? 校验
# 飞书机器人门面与身份交换（可选）：同一个企业自建应用的凭证；留空则飞书门面不装配
# 权限：im:message、im:message:send_as_bot、cardkit:card:write；事件与回调订阅选长连接
# FEISHU_APP_ID=cli_xxx
# FEISHU_APP_SECRET=...
# 每用户令牌绑定链接与 OAuth 回调的公开入口根地址（必填；用户浏览器可访问的平台入口，如 https://ai.example.com）
PLATFORM_PUBLIC_BASE_URL=https://ai.example.com
# USER_TOKEN_BIND_CODE_TTL_SECONDS=600
# 可观测性：飞书自定义机器人 webhook 与 Grafana 管理员密码（webhook 仅在启用 monitoring 时用到）
# FEISHU_WEBHOOK_URL=https://open.feishu.cn/open-apis/bot/v2/hook/...
# FEISHU_WEBHOOK_SECRET=
# FEISHU_WEBHOOK_KEYWORD=告警
GRAFANA_ADMIN_PASSWORD=改成强密码    # 必填：compose 解析全部服务时校验，任何 compose 命令都必须设置
```

- `.env` 属主与权限：`chown <部署用户>:<部署用户> .env && chmod 600 .env`，只允许属主读写；不要复制进仓库、临时目录或备份目录。
- 备份隔离：数据库备份与 `.env`、TLS 证书分开存放（见 §6「备份」），备份文件只允许属主读，并定期加密后异地/离线保存。

生成 Basic Auth 哈希（nginx 支持 APR1 与 bcrypt；任选其一，推荐 `openssl passwd -apr1`）：

```bash
openssl passwd -apr1 '换成强密码'
# 或沿用 bcrypt：
# python3 -c "import bcrypt; print(bcrypt.hashpw(b'换成强密码', bcrypt.gensalt()).decode())"
```

> Basic Auth 只拦管理后台页面（gateway 的 `location /` 反代到 admin-ui）。`/api/`、`/admin/` 不启用 Basic Auth——前端 fetch 会带 `Authorization: Bearer <JWT>`，若 nginx 同时要求 Basic 会与 Bearer 冲突；API 安全由平台 JWT + RBAC（以及前面的 Basic Auth 隐藏入口页面）保证。每用户令牌绑定落地页 `/bind-token`（凭一次性绑定码保护）与静态资源 `/assets/` 也不经 Basic Auth，否则终端用户无法从飞书链接打开绑定页。不需要 Basic Auth 时把两项留空即可。

### TLS（certbot 或 acme.sh，二选一）

未放证书时 gateway 按 HTTP 监听 80。证书就绪后需要重启 `gateway`（启动脚本会把证书探测复制到容器运行目录并切换到 HTTPS，80 只保留 ACME 与 `/healthz`，其余 301 到 443）。gateway 配置通过挂载进入容器，修改 `gateway/nginx/` 后同样需要 `docker compose restart gateway`。

**方式 A：certbot + webroot**

```bash
apt install -y certbot
mkdir -p /opt/idtp/agent-platform/deploy/acme-webroot/.well-known/acme-challenge
certbot certonly --webroot -w /opt/idtp/agent-platform/deploy/acme-webroot \
  -d demo.example.com \
  --config-dir /opt/idtp/agent-platform/deploy/certs \
  --work-dir /var/lib/letsencrypt --logs-dir /var/log/letsencrypt
```

证书会写到 `deploy/certs/live/demo.example.com/`；在 `.env` 设置 `TLS_DOMAIN=demo.example.com`，然后重启网关：

```bash
cd /opt/idtp/agent-platform && docker compose restart gateway
```

自动续期（certbot 自带 systemd timer 会执行 `certbot renew`；自定义了 config-dir，需要让续期同样指定参数）：

```bash
certbot renew --config-dir /opt/idtp/agent-platform/deploy/certs \
  --deploy-hook "cd /opt/idtp/agent-platform && docker compose restart gateway"
```

**方式 B：acme.sh + webroot**

```bash
curl https://get.acme.sh | sh -s email=you@example.com
~/.acme.sh/acme.sh --issue -d demo.example.com -w /opt/idtp/agent-platform/deploy/acme-webroot
~/.acme.sh/acme.sh --install-cert -d demo.example.com \
  --fullchain-file /opt/idtp/agent-platform/deploy/certs/fullchain.pem \
  --key-file /opt/idtp/agent-platform/deploy/certs/privkey.pem \
  --reloadcmd "cd /opt/idtp/agent-platform && docker compose restart gateway"
```

acme.sh 安装后证书是平铺的 `deploy/certs/fullchain.pem` / `privkey.pem`，入口脚本会优先探测这对文件，`TLS_DOMAIN` 可留空。

也可以显式指定证书路径（容器内路径，需位于挂载的 `/etc/nginx/certs` 下）：在 `.env` 设置 `TLS_CERT_FILE` 与 `TLS_KEY_FILE`；只要设置了其中之一但证书/私钥文件不存在，gateway 会直接启动失败，不再静默回退 HTTP。

## 3. GHCR 可见性

三个应用仓库首次推送镜像后，到 GitHub → Packages 把三个包设为 public：

- `agent-platform`
- `agent-platform-admin-ui`
- `business-systems/meeting-booking`

否则服务器 `docker pull` 会 401。镜像里只有代码、jar / 前端静态产物，不含 `.env`。

> 大陆服务器拉 `ghcr.io` 可能较慢；实测经常超时的话，把各应用仓库 workflow 里的镜像地址换成阿里云 ACR 并加登录步骤。

## 4. GitHub Secret 与环境保护

**本部署仓库**配（Settings → Secrets and variables → Actions）：

| 名称 | 用途 |
|---|---|
| `SSH_HOST` / `SSH_USER` / `SSH_PORT` | 服务器登录（端口可省略，默认 22） |
| `SSH_KEY` | 部署专用私钥（无 passphrase） |
| `SSH_KNOWN_HOSTS` | 服务器主机公钥（`known_hosts` 行，固定指纹，防止中间人劫持；不配置则部署直接失败） |

推荐在 Settings → Environments 新建 `production` 并配置保护规则（如 Required reviewers）；workflow 的 deploy job 已绑定 `environment: production`，启用后发布需审批通过才执行。建议把上述 SSH Secrets 放在该 environment 下，并给部署任务保持最小权限（workflow 已显式声明 `permissions: contents: read`）。SSH 账号使用专用部署用户（只授予 compose/rsync 所需目录权限，优先不用 root）。

`business-systems` 仓库也需配一份用于它自己的发布；`agent-platform` 与 `agent-platform-admin-ui` 只构建推送镜像，**不需要**服务器密钥。

### 首次生成

```bash
ssh-keygen -t ed25519 -C "github-actions-idtp" -f ~/.ssh/idtp_deploy -N ""
# 公钥追加到服务器部署用户 ~/.ssh/authorized_keys，私钥内容填入 SSH_KEY Secret

# 生成 SSH_KNOWN_HOSTS：在可信网络扫描后人工核对主机指纹，把输出整行填入 Secret
ssh-keyscan -p 22 -H <服务器 IP 或域名>
# 与服务器控制台/云厂商显示的指纹核对一致后再保存，不要直接盲信扫描结果
```

### 定期轮换

建议每 90–180 天、或人员变动/疑似泄露时轮换：

1. 生成新密钥对（如 `~/.ssh/idtp_deploy_202606`），把新公钥追加到服务器部署用户 `~/.ssh/authorized_keys`；
2. 更新 GitHub 的 `SSH_KEY` Secret（按需同步 `SSH_HOST` / `SSH_USER` / `SSH_PORT`；若服务器主机密钥变化，同步核对并更新 `SSH_KNOWN_HOSTS`）；
3. 在 Actions 手动触发一次部署，确认新密钥可登录并完成发布；
4. 从服务器 `~/.ssh/authorized_keys` 删除旧公钥，并安全删除本地旧私钥；
5. 确认 Actions 运行记录无异常，再把旧公钥相关记录清理完毕。

## 5. 首次部署

1. `business-systems` 推 `main`：测试 → 构建 booking 镜像 → 同步 stub 目录与 compose → 拉镜像启动（接真实后台的生产环境不做这一步）。
2. 管理后台发版：在 `agent-platform-admin-ui` 提交并推 `v*` tag（如 `v0.5.0`）→ Actions 跑 `npm ci && npm run build` → 推送 `agent-platform-admin-ui:v0.5.0`；记下版本 tag。
3. 平台发版：在 `agent-platform` 提交并推 `v*` tag（如 `v0.5.0`）→ Actions 跑 `mvn test` → 推送 `agent-platform:v0.5.0`；记下版本 tag。
4. 在本部署仓库 Actions → Run workflow：填写 `platform_tag` 与 `admin_ui_tag`（必填，填第 2、3 步的版本 tag；某一侧本次没改就沿用上一版 tag）→ rsync compose/gateway/monitoring 到服务器（`.env`、证书、ACME webroot、`contracts/` 留在服务器，不覆盖也不删除）→ 拉取两个镜像 → `up -d` → `restart gateway` → 探活（平台 `/ping` 与 gateway `/healthz`）。

> 应用仓库只在推 `v*` tag（`git tag -a v0.5.0 -m "release v0.5.0" && git push origin v0.5.0`）时构建镜像，普通 `main` 提交不产生镜像，也不维护 `latest`；每个版本只保留一个 `:<版本号>` 镜像。需要重建某个版本时在 Actions 重跑对应 tag 的 workflow。

打开 `http://服务器IP/`（或配置证书后的 `https://域名/`）：若启用 Basic Auth 会先弹出认证框；登录后进入管理后台，发送一句话，SSE 事件应逐条出现，而不是等回答结束一次性刷出。入口有问题时看 `docker compose logs gateway`，页面静态服务看 `docker compose logs admin-ui`，平台问题看 `docker compose logs agent-platform`。

## 6. 更新与回滚

- 后端更新：`agent-platform` 提交并推送新的 `v*` tag（例如 `v0.5.1`）→ 自动构建 `:<版本号>` 镜像 → 在本仓库触发发布，填写新的 `platform_tag`（前端 tag 可保持不变）。
- 管理后台更新：`agent-platform-admin-ui` 提交并推送新的 `v*` tag → 自动构建 `:<版本号>` 镜像 → 在本仓库触发发布，填写新的 `admin_ui_tag`（后端 tag 可保持不变）。
- 网关/监控/编排配置更新：修改本仓库对应文件并推 `main` → 在本仓库触发发布（脚本会同步配置并重启 gateway，两个 tag 沿用当前版本）。
- 业务系统：在 `business-systems` 仓库按原流程发布；stub 目录和 compose 由该仓库 workflow rsync 同步。
- 回滚：在本仓库触发发布，把对应 tag 换回旧版本号；或直接登录服务器用旧版本镜像启动：

```bash
cd /opt/idtp/agent-platform
APP_IMAGE=ghcr.io/<owner>/agent-platform:<旧版本 tag> \
ADMIN_UI_IMAGE=ghcr.io/<owner>/agent-platform-admin-ui:<旧版本 tag> \
docker compose up -d
docker compose restart gateway
```

- 备份（与 `.env` 分开存放；备份文件仅属主可读，演示环境可加 cron）：

  ```bash
  mkdir -p /opt/idtp/backup && chmod 700 /opt/idtp/backup
  (umask 077; docker exec agent-platform-postgres pg_dump -U postgres agent_platform \
    | gzip > "/opt/idtp/backup/agent-platform-$(date +%F).sql.gz")
  ```

  备份目录不要放 `.env`、TLS 证书或连接凭证；建议加密后异地/离线保存，并定期做恢复演练。

## 7. 首次部署后改密码

`admin/admin123`、`staff01/staff123` 是公开的。管理后台「用户管理」页可新建账号、停用/改角色，但没有改密接口；直接在数据库更新哈希：

```bash
python3 - <<'PY'
import base64, hashlib, os
password = "换成强密码"
salt = os.urandom(16)
dk = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 210000, 32)
print(f"pbkdf2$210000${base64.b64encode(salt).decode()}${base64.b64encode(dk).decode()}")
PY
```

```bash
docker exec -i agent-platform-postgres psql -U postgres -d agent_platform \
  -c "UPDATE app_user SET password_hash='<上面的输出>' WHERE username='admin';"
```

## 8. 边界

- 这是单实例演示环境：没有多副本、共享确认状态、工具级限流与审计配额。
- Basic Auth 只隐藏管理后台页面，不替代平台自身的 RBAC；公开演示前仍要改种子密码，并在 LLM 供应商侧设置额度上限。
- 没有域名/证书时流量走明文 HTTP，只适合临时验证；有域名后尽快按上文切 HTTPS。
- 平台 8000、Actuator 8081 与全部监控端口只绑服务器回环；公网只暴露 gateway 的 80/443；admin-ui 只在 compose 内网提供 80。
- 两个应用仓库各自独立构建镜像；平台先于业务系统启动时，契约对账会在下一轮自动补齐。

## 9. 设计取舍

| 选择 | 原因 |
|---|---|
| 应用仓库只产镜像，部署编排独立成本仓库 | 前端、后端、部署三层职责清晰：`agent-platform` / `agent-platform-admin-ui` 不持有服务器密钥与生产编排；本仓库统一管理 compose、网关、监控、证书约定与发布，回滚切镜像 tag 即可 |
| 入口网关放部署仓库 | nginx 的 TLS、Basic Auth、静态/API 路由与 SSE 策略属于基础设施入口，不归前端也不归后端；前端镜像只负责静态托管，gateway 由本仓库配置并挂载进官方 nginx 镜像 |
| Runner 构建镜像 → GHCR，服务器只 `pull` | 生产机不装 JDK/Maven/Node；应用仓库同一 commit 产出同一镜像；服务器只同步运行时配置并拉镜像；构建失败不占线上资源 |
| 手动触发部署 | 演示环境不需要每次 push 都上线；应用仓库只在推 `v*` tag 时构建版本镜像（不维护 latest），真正上线由本仓库手动发布并填写两个版本 tag |
| 服务器不 clone，改用 rsync | compose / gateway / monitoring 是运行时文件；`.env`、TLS 证书、ACME webroot 与 `contracts/` 契约文件留在服务器由人工维护，不参与 rsync、`--delete` 也不会删除它们 |
| 业务系统暂保留各自编排 | `business-systems` 是独立栈、独立发布；如后续服务继续增多，可把它的 compose 也收进本仓库按同样方式发布 |

代价：依赖 GHCR（大陆拉取可能慢，可换 ACR）；三个镜像包要设为 public；本部署仓库需配 SSH Secret；本地完整启动需先准备两个应用镜像。

## 10. 本地运行

```bash
# 1. 在应用仓库准备本地镜像（或使用 GHCR 镜像并设置 APP_IMAGE / ADMIN_UI_IMAGE）
cd ../agent-platform && docker build -t agent-platform:local .
cd ../agent-platform-admin-ui && docker build -t agent-platform-admin-ui:local .

# 2. 在本仓库配置 .env 并启动
cd ../agent-platform-deploy && cp .env.example .env   # 填 JWT_SECRET、CREDENTIAL_ENCRYPTION_KEY、DB_PASSWORD、GRAFANA_ADMIN_PASSWORD 等；模型配置在管理后台「模型配置」填写
docker compose up -d
# 前端本地开发可在 agent-platform-admin-ui 中 npm run dev（代理 /api、/admin 到 localhost:8000）

# 3. 可选：起监控组件
docker compose --profile monitoring up -d
```

修改 `gateway/nginx/` 后执行 `docker compose restart gateway` 重新渲染并加载配置。

## 11. 可观测性（可选，monitoring profile）

监控组件默认不启动，发布 workflow 只启默认服务（postgres + agent-platform + admin-ui + gateway）；`monitoring/` 配置随 workflow 同步，需要监控时在服务器手动启用一次。之后日常发布不会把监控容器当孤儿删除，也不会把你手动停掉的 Grafana 重新拉起：

```bash
cd /opt/idtp/agent-platform
docker compose --profile monitoring up -d --no-build
```

- `GRAFANA_ADMIN_PASSWORD` 在 `.env` 中必填：compose 解析全部服务时用 `:?` 校验，缺失或为空会直接让**任何** compose 命令报错（包括只启默认服务的发布），所以不要等首次启用监控才设置；Grafana 不再有默认 admin/admin 密码。飞书告警还需 `FEISHU_WEBHOOK_URL`（以及机器人开了签名/关键词校验时的 SECRET / KEYWORD），未配 webhook 时转发器日志提示未配置并丢弃告警。
- 监控容器已设内存上限：Prometheus 300m、Loki 300m、Grafana 300m、Promtail 128m、Alertmanager 100m、转发器 64m。
- 所有监控端口（Grafana 3000、Prometheus 9090、Alertmanager 9093、转发器 9095、Loki 3100）以及平台 Actuator 8081 只绑服务器 `127.0.0.1`，经 SSH 隧道访问：`ssh -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 -L 8081:127.0.0.1:8081 user@server`。
- 4G 内存紧张时 `docker compose stop grafana`（后续发布不会自动拉起），用 `curl 127.0.0.1:8081/actuator/prometheus`、`docker compose logs`、Loki HTTP API 兜底。
- 指标清单、告警规则与演练步骤见平台仓库 `docs/architecture/OBSERVABILITY.md`；选型见决策 12。

## 12. 飞书机器人门面（可选）

- 服务器 `.env` 配置 `FEISHU_APP_ID` / `FEISHU_APP_SECRET`（同一个企业自建应用同时服务机器人门面与 `/api/v1/auth/exchange`）；容器启动后应用日志出现 `飞书长连接已就绪` 表示连上；不配则整个 `feishu/` 不装配，平台照常运行。
- 飞书开放平台：企业自建应用添加机器人能力，开通 `im:message`、`im:message:send_as_bot`、`cardkit:card:write`；「事件与回调」订阅方式选**长连接**，订阅 `im.message.receive_v1` 与 `card.action.trigger`，发布版本。平台侧无需额外入站端口（阶段 0.2 已实测长连接卡片回调通过）。
- 用户绑定：管理员可在管理后台「入站身份绑定」页绑定，或调用 `PUT /admin/identities/feishu/{open_id}`（`userId` 为平台用户 id，例如 `staff01` 对应 2）；出站业务系统账号在「业务系统映射」页维护。未绑定的用户私聊机器人会收到「请联系管理员绑定」提示。
- 当前仅支持与机器人**私聊**发文本消息；群聊、非文本消息会收到提示。回复是 CardKit 流式卡片（状态区 + 正文区），敏感操作另发独立确认卡片，点击后 toast 提示并继续执行；回调超时（默认 300 秒）后点击提示「已超时，请重新发起」。
- 实现与约束见平台仓库 `docs/decisions/13-飞书门面.md`。

## 13. 静态契约托管（真实后台不暴露 OpenAPI 时）

真实存量后台不改源码、不要求暴露 `/openapi.json` 或 `/v3/api-docs`，则人工维护一份 OpenAPI 3 / Swagger 2.0 的 JSON 契约放到服务器 `/opt/idtp/agent-platform/contracts/`（与 `.env`、证书同类的运行时文件：不进 git，发布 workflow 的 rsync 排除 `contracts/`，`--delete` 不覆盖也不删除），由 gateway 把 `./contracts` 只读挂载到 `/var/www/contracts`，nginx 在 `/contracts/` 下提供 GET 静态文件（只允许内网来源访问，不挂 Basic Auth）：

- 契约文件人工上传（`scp` 或直接在服务器编辑）；替换后下一次请求即生效，无需重启 gateway 或平台，在管理后台触发同步或等下一次 5 分钟对账即可。
- 本地开发：把文件放进本地 `agent-platform-deploy/contracts/`（`.gitignore` 已忽略 `contracts/*.json`）。
- 管理后台「契约来源」：契约地址填 `http://gateway/contracts/<文件名>.json`，契约拉取认证选 `none`；**调用基地址显式填真实后台地址**（静态契约的 URL origin 是 nginx，不能默认取 origin）。
- 平台只解析 JSON，所以契约文件必须是 JSON 而非 YAML。维护约定与本地样例见 `contracts/README.md`。
- 新工具默认禁用，由管理员在工具目录启用并配置权限/确认治理。
