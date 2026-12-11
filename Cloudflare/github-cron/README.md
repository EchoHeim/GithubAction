# 仓库外的定时器（Cloudflare Worker → GitHub `workflow_dispatch`）

一个 Worker 管两条定时线，都靠 Cloudflare Cron Trigger 打到 GitHub 的
`/actions/workflows/{file}/dispatches` 接口：

| 任务 | 北京时间 | 频率 | 传给 workflow 的 inputs |
|---|---|---|---|
| 富途种子 `futu_seed.yml` | 09:07 / 12:07 / 15:07 / 18:07 / 21:07 / 00:07 / 03:07 / 06:07 | 8 次/天 | — |
| 网站签到 `check_in.yml` | 09:00 | 1 次/天 | `site: scheduled` |

线上：**<https://github-cron.shilong-native.workers.dev>**（`/health` 可探活，
`/run?key=…` 需 `TRIGGER_KEY`）

## 为什么要这个东西

GitHub 的 `schedule` 是 best-effort，这个仓库实测已经被降到 **约 2 次/天**：

| 期间 | cron 给的触发点 | 实际跑 | 实际间隔 |
|---|---|---|---|
| 富途 12-07 ~ 12-09 | 12 点/天（`0 1-23/2`） | 2 次/天 | 11h04 / 11h14 / 13h56 |
| 富途 12-09 ~ 12-11 | 8 点/天（`17 1-23/3`） | 2 次/天 | 14h22 / 19h09 |
| 网站签到 12-08 ~ 12-10 | 1 点/天（`22 22`） | 1 次/天，但**晚 12 小时** | 12-10 那次 18:29 才跑 |

两次都普遍**晚 1~2 小时**才建 run；签到只有一个点也能拖半天。
说明整仓库的 schedule 都挤在同一个积压队列里被合并了。

结论：**加 cron 点数不会提高执行次数**。而 `workflow_dispatch` 走的是普通事件队列，
秒级建 run，完全不经过那个调度器 —— 所以把"定时"这件事挪到仓库外面做。

```
Cloudflare Cron Trigger
        │  POST /repos/EchoHeim/GithubAction/actions/workflows/<file>/dispatches
        ▼
GitHub 立刻建 run（event = workflow_dispatch）
        ▼
workflow 照常跑
```

## 部署（约 10 分钟，一次性）

### 1. 建一个 fine-grained PAT

<https://github.com/settings/personal-access-tokens/new>

| 项 | 填什么 |
|---|---|
| Token name | `github-cron-dispatch` |
| Expiration | 1 年（到期前记得换，换完只需要重跑第 4 步） |
| Resource owner | `EchoHeim` |
| Repository access | Only select repositories → `EchoHeim/GithubAction` |
| Permissions | Repository permissions → **Actions: Read and write**（Metadata 会自动带 read） |

生成后是一串 `github_pat_...`，**只显示一次**。

### 2. 先在本机验一下 token（不用等部署）

```bat
set GH_TOKEN=github_pat_xxx
dispatch-now.cmd -CheckIn      :: 打一次网站签到
dispatch-now.cmd               :: 打一次富途种子
```

返回 `OK 204` 就是通了；`401/403` 是权限/过期，`404` 是仓库或文件名写错，
`422` 是 inputs 名字对不上（比如 `site` 拼错）。

> 用 `.cmd` 而不是 `.ps1`：这个仓库在 `\\fs.local\` 这种 UNC 路径上，
> 网络路径的 ps1 会被执行策略直接拦掉，`.cmd` 里用 `-ExecutionPolicy Bypass` 绕过去了。

### 3. 让 wrangler 能在这个 UNC 路径下用

`npm` / `npx` 会起一个 `cmd.exe`，而 **cmd 不支持 UNC 作为当前目录**，会退回
`C:\Windows` —— 于是 wrangler 找不到 `wrangler.toml`，报
`Could not detect a directory containing static files`。两种解法，选一个：

```bat
:: 解法 A（推荐）：映射一个盘符，之后所有 wrangler 命令都是普通的
net use X: \\fs.local\工程 /persistent:yes
X:
cd X:\05黄世龙\GithubAction\Cloudflare\github-cron
npx --yes wrangler@4 login
```

```bat
:: 解法 B：不映射，直接用本目录里的 deploy.cmd
:: 它内部一律带 -c <wrangler.toml 绝对路径>，不依赖当前目录
"\\fs.local\工程\05黄世龙\GithubAction\Cloudflare\github-cron\deploy.cmd" -DryRun
```

## 4. 部署：一条命令

先在本目录放两个文件（都已在 `.gitignore` 里，绝不入库），各一行：

| 文件 | 内容 |
|---|---|
| `.cf_token` | Cloudflare API Token |
| `.gh_token` | GitHub PAT（`github_pat_...`） |

```bat
setup.cmd
```

它就干完四件事：检查认证 → `wrangler deploy`（顺带装上两条 cron）→ 写 secret
`GH_TOKEN` / 自动生成 `TRIGGER_KEY` → 打 `/health` 和 `/run` 现场验活，最后打印
worker 域名和两条 cron 供你核账。

只改代码、不动密钥时用 **`deploy.cmd`** 就够了（`deploy.cmd -DryRun` 只打包）。

> **执行顺序不能反**：`wrangler secret put` 要求的脚本必须已经存在，所以 setup.ps1
> 是先 deploy 再写 secret。反过来的报错是 Cloudflare 的 404/403，很容易误判成权限问题。

## 踩过的坑（都是实际撞出来的）

| 现象 | 真因 |
|---|---|
| `wrangler deploy` 报 `You need to register a workers.dev subdomain`，但 Dashboard 里明明有 `xxx.workers.dev` | token 少了 `帐户设置: 读取/编辑`，读不到 subdomain 字段，wrangler 据此误判成"没注册"。补上即可，不用真去建子域 |
| `wrangler deploy` 报 `No access to the specified resource`（`/workers/scripts/...`） | 选了 `Workers: 编辑`，但那个组不管脚本上传。要选 **`Workers 脚本: 编辑`**（两个不同的权限组，中文只差两个字） |
| `PUT /accounts/{id}/workers/subdomain` 报 `Authentication error`；`POST` 报 `Method not allowed for this authentication scheme` | 子域只能从 Dashboard 或全局 API Key 改，API Token 这条路走不通 |
| `wrangler login` 报 `Timed out waiting for authorization code` | OAuth 回调只等两三分钟，注册新号来不及；先把 dash 登好再来 |
| `Unable to resolve Cloudflare's API hostname` | 这台机器 DNS 偶发抖动，setup.ps1 已内置 3 次重试 |

## 验证

```bat
npx --yes wrangler@4 tail          :: 实时日志，正常每班一条 status:204

curl "https://github-cron.<你的子域>.workers.dev/run?key=<TRIGGER_KEY>"
curl "https://github-cron.<你的子域>.workers.dev/run?key=<TRIGGER_KEY>&target=check_in"
```

`/run` 不带 `target` 会把两条线都打一遍；`target` 按 workflow 文件名模糊匹配。

判断到底是谁触发的：看 run 的 `event` 字段。

| event | 含义 |
|---|---|
| `workflow_dispatch` | Worker 打的（想要的就是这个） |
| `schedule` | 那条兜底 cron 侥幸跑起来的（富途还有；签到已移除） |
| `push` | 推代码顺带跑的 |

## 加一条新任务

1. `wrangler.toml` 的 `crons` 数组里加一条（UTC）；
2. `src/index.js` 的 `SCHEDULE` 里加 `'<同一条 cron>': [{ workflow: 'xxx.yml', inputs: {...} }]`；
3. `node test/dispatch.test.mjs`、`deploy.cmd -DryRun`、`deploy.cmd`。

两边的 cron 字符串必须一字不差 —— `scheduled()` 拿到的 `event.cron` 就是拿它查表的，
对不上只会打一行 `unmapped-cron` 日志、什么都不触发。

> Cloudflare 的 cron 一律 **UTC**：`0 1 * * *` = 北京时间 09:00。

## 改频率

只改 `wrangler.toml` 里那一行，然后 `deploy.cmd`：

| 想要 | 富途那条 crons |
|---|---|
| 8 次/天（当前） | `"7 1,4,7,10,13,16,19,22 * * *"` |
| 6 次/天 | `"7 */4 * * *"` |
| 4 次/天 | `"7 */6 * * *"` |
| 12 次/天 | `"7 */2 * * *"` |

## 出问题怎么查

| 现象 | 原因 |
|---|---|
| `wrangler tail` 里 `status:401` | PAT 过期或被撤销 → 重新建，重跑第 4 步 |
| `status:403` | PAT 权限没给 Actions: write |
| `status:404` | workflow 文件名改过了，或 `master` 分支不存在 |
| 日志只有 `unmapped-cron` | `wrangler.toml` 和 `SCHEDULE` 的 cron 字符串不一致 |
| `422` | inputs 名字对不上（workflow 里没这个 input） |
| 日志正常但 Actions 没新 run | workflow 被禁用，或 `on:` 里没有 `workflow_dispatch` |
| 富途一天只有 2~3 条 | Worker 没部署成功，实际还是 cron 在跑 |

## 自检（不需要 token、不需要联网）

```bash
node test/dispatch.test.mjs
```

11 项：两条 cron 的映射、`check_in` 的 `inputs.site=scheduled`、未映射的 cron 不触发、
失败重试、`/run` 口令、`target` 过滤、状态码映射。
真调 GitHub 的部分只能部署后用 `/run?key=` 验。
