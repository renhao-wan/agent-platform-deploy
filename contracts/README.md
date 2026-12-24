# 手工维护的 OpenAPI 契约（运行时挂载）

真实业务后台（存量系统）不改源码、不要求暴露 `/openapi.json` / `/v3/api-docs` 时，由接入方手工维护一份接口文档，作为**运行时文件**放到服务器上，经目录只读挂载交给 gateway 的 nginx 静态托管；不提交进仓库，也不随发布同步。

## 存放与挂载

- 服务器目录：`/opt/idtp/agent-platform/contracts/`（首次发布 workflow 会建好目录）。契约文件由人工上传（如 `scp contracts/iot-pillot.json user@server:/opt/idtp/agent-platform/contracts/`）或直接在服务器编辑。本目录 `.json` 已被 `.gitignore` 忽略，发布 workflow 的 rsync 也排除 `contracts/`，`--delete` 不会覆盖或删除服务器上的契约——与 `.env`、TLS 证书同类。
- 本地运行：直接把文件放进本地 `agent-platform-deploy/contracts/` 即可（同样不进 git）。
- gateway 把 `./contracts` 只读挂载到容器的 `/var/www/contracts`，nginx 在 `/contracts/` 下提供 GET 静态文件（仅允许内网来源访问，不挂 Basic Auth）。替换文件后下一次请求即生效，无需重启 gateway 或平台。

## 平台来源登记

- 平台容器（同一 compose 网络）登记契约来源时，契约地址填：

  ```
  http://gateway/contracts/<文件名>.json
  ```

  契约拉取认证选 `none`。服务器本机或同内网排障可用 `http://127.0.0.1/contracts/<文件名>.json`。
- **调用基地址必须显式填写真实业务后台地址**（如本地 `http://host.docker.internal:8080`，服务器填后台内网地址）。平台默认会取契约 URL 的 origin 作为调用基地址，而静态契约的 origin 是 gateway（nginx），不是业务后台。
- 平台只解析 JSON，不支持 YAML；文件须为 OpenAPI 3.x 或 Swagger 2.0 的 JSON。
- 上传或更新契约后在管理后台触发同步（`POST /admin/sources/sync`）或等下一次 5 分钟对账，无需重启平台。
- 真实后台只需要提供业务接口本身，并按实际鉴权方式配置身份模式与连接凭证。

## 维护约定

- 每个操作有稳定、唯一、可读的 `operationId`，上线后不随意改名；`summary` 写成动作句，直接决定模型选择工具的准确率。
- `x-required-permission`、`x-require-confirm` 是可选的建议声明；不写时管理员在平台工具目录配置权限要求与人工确认（管理员设置优先于契约声明）。
- 新导入的工具默认禁用，管理员在管理后台「工具目录」按需启用。
- 不要把真实密钥、令牌或用户数据放进契约文件（虽然仅内网可读，它仍是可被平台拉取的静态文件）。

## 当前本地样例（未入库）

- `iot-pillot.json`：由 `iot-pillot/apps/api/docs/swagger.json`（Swagger 2.0，79 个操作）整理，补充稳定 `operationId`（`方法 + 路径` 驼峰命名，如 `getAdminCandidates`、`postAdminCandidatesIdAdvance`）。仅存在于本地工作区用于演示，上传到服务器 `contracts/` 后才生效；不进 git。
- `openalex.json`：手工维护的 OpenAlex 开放学术图谱精简契约（OpenAPI 3，4 个只读接口：论文检索、论文详情、学者检索、机构检索）。来源登记：契约地址 `http://gateway/contracts/openalex.json`，调用基地址 `https://api.openalex.org`，身份模式 `shared-service-account`，连接凭证策略 `none`，契约拉取认证 `none`。全部为只读公开查询，未声明权限与人工确认。
- `open-meteo.json`：手工维护的 Open-Meteo 天气精简契约（OpenAPI 3，1 个只读接口：按经纬度查当前/逐小时/逐日天气预报）。来源登记：契约地址 `http://gateway/contracts/open-meteo.json`，调用基地址 `https://api.open-meteo.com`，身份模式 `shared-service-account`，连接凭证策略 `none`，契约拉取认证 `none`。只读公开查询，未声明权限与人工确认。
- `tavily.json`：手工维护的 Tavily 联网搜索精简契约（OpenAPI 3，1 个只读接口：`POST /search` 联网搜索并可选返回 AI 摘要）。来源登记：契约地址 `http://gateway/contracts/tavily.json`，调用基地址 `https://api.tavily.com`，身份模式 `shared-service-account`，连接凭证策略 `static-header`（`headerName=Authorization`，`headerValue=Bearer <Tavily API Key>`），契约拉取认证 `none`。只读查询，无需人工确认。
