# 富途种子 · 外部定时 dispatch（Cloudflare Worker）

## 为什么要这个东西

GitHub 的 `schedule` 是 best-effort，这个仓库实测已经被降到 **约 2 次/天**：

| 期间 | cron 给的触发点 | 实际跑 | 实际间隔 |
|---|---|---|---|
| 12-07 ~ 12-09 | 12 点/天（`0 1-23/2`） | 2 次/天 | 11h04 / 11h14 / 13h56 |
| 12-09 ~ 12-11 | 8 点/天（`17 1-23/3`） | 2 次/天 | 14h22 / 19h09 |

两次都普遍**晚 1~2 小时**才建 run。同仓库的 `网站签到` 一天只有一个 cron 点，
实际晚了 12 小时 —— 整仓库的 schedule 都在一个积压队列里排着。

结论：**加 cron 点数不会提高实际执行次数**，只会多出几个被合并掉的点。

而 `workflow_dispatch` 走的是普通事件队列，秒级建 run，完全不经过那个调度器。
所以把"定时"这件事挪到仓库外面来做。

## 它怎么工作

```
Cloudflare Cron Trigger（每 3 小时）
        │  POST /repos/EchoHeim/GithubAction/actions/workflows/futu_seed.yml/dispatches
        ▼
GitHub 立刻建一个 run（event = workflow_dispatch）
        ▼
futu_seed.yml 照常跑 Selenium → 浇水 + 帮好友施肥 → 飞书卡片
```

`futu_seed.yml` 里那条 cron 保留着，只在 Worker 挂掉/欠费/token 过期时补位。

## 部署（5 步，约 10 分钟）

### 1. 建一个 fine-grained PAT

<https://github.com/settings/personal-access-tokens/new>

| 项 | 填什么 |
|---|---|
| Token name | `futu-seed-dispatch` |
| Expiration | 1 年（到期前记得换，换完只需要重跑下面第 4 步） |
| Resource owner | `EchoHeim` |
| Repository access | Only select repositories → `EchoHeim/GithubAction` |
| Permissions | Repository permissions → **Actions: Read and write**（Metadata 会自动带 read） |

生成后是一串 `github_pat_...`，**只显示一次**。

### 2. 先在本机验一下 token（不用等部署）

```bat
set GH_TOKEN=github_pat_xxx
dispatch-now.cmd
```

返回 `OK 204` 就是通了；`401/403` 是权限/过期，`404` 是仓库或文件名写错。
成功的话 GitHub Actions 列表里应该立刻多一条 run。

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
cd X:\05黄世龙\GithubAction\Cloudflare\futu-seed-cron
npx --yes wrangler@4 login
```

```bat
:: 解法 B：不映射，直接用本目录里的 deploy.cmd / deploy.ps1
:: 它们内部一律带 -c <wrangler.toml 绝对路径>，不依赖当前目录
"\\fs.local\工程\05黄世龙\GithubAction\Cloudflare\futu-seed-cron\deploy.cmd" -DryRun
```

`-DryRun` 只打包不部署，返回 `Total Upload: 2.43 KiB` 就说明配置和代码都没问题。

### 4. 存密钥 + 部署

```bat
:: 在 X: 下（解法 A）
deploy.cmd -Token github_pat_xxx -TriggerKey my-key

:: 或者手动两条（等价）
npx --yes wrangler@4 secret put GH_TOKEN
npx --yes wrangler@4 deploy
```

`deploy.cmd` 会把 `-Token` 写进 `GH_TOKEN`、`-TriggerKey` 写进 `TRIGGER_KEY`，
然后部署。密钥存在 Cloudflare 侧，不会进仓库、不会出现在 `wrangler.toml` 里。

部署输出里会给一个 `https://futu-seed-cron.<你的子域>.workers.dev`。

## 验证

```bat
:: 看实时日志（另一个窗口开着），正常应该每 3 小时出现一条 status:204
npx --yes wrangler@4 tail

:: 立刻手动打一发
curl "https://futu-seed-cron.<你的子域>.workers.dev/run?key=<TRIGGER_KEY>"
```

成功标志：Actions 页面里出现 `event = workflow_dispatch` 的 run；之后每天应该有
**8 条**（北京时间 09:07 / 12:07 / 15:07 / 18:07 / 21:07 / 00:07 / 03:07 / 06:07）。

> 判断到底是谁触发的：run 的 `event` 字段。`workflow_dispatch` = Worker 打的，
> `schedule` = 那条兜底 cron 侥幸跑起来的。一天里如果还有 `schedule`，说明 Worker 没生效。

## 改频率

只改 `wrangler.toml` 里那一行，然后 `npx wrangler deploy`：

| 想要 | crons |
|---|---|
| 8 次/天（当前） | `"7 1,4,7,10,13,16,19,22 * * *"` |
| 6 次/天 | `"7 */4 * * *"` |
| 4 次/天 | `"7 */6 * * *"` |
| 12 次/天 | `"7 */2 * * *"` |

Cloudflare 的 cron 一律按 **UTC**：`7 1 * * *` = 北京时间 09:07。

> 上限提醒：富途自己的「今日剩余浇水次数」是一次运行只浇 1 次，如果这个额度是 3，
> 那天最多也就消耗 3 次，其余班次的价值全在「帮好友施肥」。别一味往上堆频率，
> 先看飞书卡片里「已给 N 位好友施肥」是不是稳定不为 0。

## 出问题怎么查

| 现象 | 原因 |
|---|---|
| `wrangler tail` 里 `status:401` | PAT 过期或被撤销 → 重新建，重跑第 4 步 |
| `status:403` | PAT 权限没给 Actions: write |
| `status:404` | `futu_seed.yml` 改名了，或 `master` 分支不存在 |
| 日志正常但 Actions 没新 run | 看 `futu_seed.yml` 是否被禁用；`on:` 里是否还有 `workflow_dispatch` |
| 一天只有 2~3 条 | Worker 没部署成功，实际还是 cron 在跑（run 的 event 会是 `schedule` 而不是 `workflow_dispatch`） |

## 自检（不需要 token、不需要联网）

```powershell
node test/dispatch.test.mjs
```

验的是发出去那一发请求的样子：URL、方法、鉴权头、body、失败重试、`/run` 口令校验、
状态码映射。真调 GitHub 的部分只能部署后用 `/run?key=` 验。
