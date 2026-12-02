# GuardianVault 技术设计（草案 v0.1）

> 状态：待拍板。本文档回答「技术栈、架构、数据结构、大致实现」四件事。
> 依据：README.md（规格书，接口已冻结）+ OPEN-QUESTIONS.md（已核实事实 F1–F11）。
> 编写日期：2026-11-27

---

## 1. 从 Gno 现实得来的三条硬约束

这三条不是选择，是平台事实。它们直接决定了架构长什么样。

### 约束一：收款只能「推」，不能「拉」

`chain/banker` 源码确认：`SendCoins(from, to, amt)` 要求 `from == 本 realm 地址`，没有任何 `transferFrom` 式的拉取。
用户存款的唯一方式是发交易时附带 `-send`，钱落到 realm 地址。

### 约束二：读「本次到账金额」必须 `IsUserCall()` 与 `OriginSend()` 成对使用

安全指南 §5.5 与 Effective Gno 都明确点名：`unsafe.OriginSend()` 返回的是**原始交易的信封**，不是本 realm 实收。
若中间隔了一个包装合约或 `maketx run` 的临时 realm，信封金额可能已被中间人吃掉，而 `OriginSend()` 依然显示全额。

成对写法（缺一半就破）：

```gno
if !cur.Previous().IsUserCall() { panic("deposit must be a direct EOA call") }
amt := unsafe.OriginSend().AmountOf("ugnot")
```

- 只用 `OriginSend()` 不加守卫 → 金额是假的。
- 只用守卫不读金额 → 用户可以白嫖。
- 用 `IsUser()` 而不是 `IsUserCall()` → `IsUser()` 也接受 `MsgRun` 临时 realm，守卫失效。

> **与安全指南 §5.8 的表面冲突**：§5.8 说「凡声明了 crossing 函数又 import `chain/runtime/unsafe` 的 realm 都是红旗」。
> 但 §5.5 与 Effective Gno 又要求用 `unsafe.OriginSend()` 核验付款。
> 裁定：`unsafe` 只用于读信封金额，**绝不用于取身份**（身份永远来自 `cur.Previous()`）；import 集中在一个文件并写注释说明用途。

### 约束三：所有金库共用一个 realm 地址

因此 `banker.GetCoin(realmAddr, "ugnot")` 是全部金库的合计，无法区分单个 vault。
**内部 `Balance int64` 记账不是优化，是唯一正确做法。**

推论（代码中标注，并用测试固定）：

- 一个 vault 的记账错误会污染全部金库，因为钱在同一个池子里。
- 不变量只能写成 `sum(Balance) <= 链上余额`，永远不可能写成 `==`：任何人都能往 realm 地址打钱而不走 `Deposit`。

---

## 2. 一条实现红线：`RealmSend` banker 是不可撤销授权

`chain/banker/banker.gno` 源码注释原文：

> minting a banker is an IRREVOCABLE grant of spending authority over that address. Passing a realm value to code you do not fully trust is therefore equivalent to handing over that authority permanently.

`BankerTypeRealmSend` 能被持久化、能跨交易使用、没有过期与撤销。**谁拿到它，谁就能花掉 realm 地址上所有金库的钱。**

因此：

| 红线 | 说明 |
|---|---|
| R1 | `RealmSend` banker 必须即用即弃，**绝不存入状态、绝不作为参数传给自己 realm 之外的代码** |
| R2 | 绝不把 `cur` 传给任何外部回调或接口实现 |
| R3 | `Render` 等只读路径一律用 `banker.NewReadonlyBanker()`（无需 realm 权能），不用 `RealmSend` |

例外：`BankerTypeOriginSend` 不可持久化（构造时携带 realm 值，持久化过程会拒绝），所以它是安全的，但我们不需要它——`Deposit` 用 `OriginSend()` 读数即可。

---

## 3. 技术栈

| 层 | 选择 | 理由 |
|---|---|---|
| 语言 | Gno（`gnomod.toml`，`gno = "0.9"`） | 平台唯一选项；版本在装完工具链后钉死（B1） |
| 托管形态 | **单个 realm**，无 pure package | 数据面只有一份，拆包只会增加跨包暴露面 |
| 外部依赖 | **零**。只用 `chain` / `chain/banker` / `chain/runtime` / `chain/runtime/unsafe` / `time` / `strconv` / `strings` | 参赛项目要能被评委一眼读完；引三方库等于要求评委也去读那个库 |
| 状态持久化 | 包级未导出变量 `var vaults []*Vault` | Gno 自动持久化包级变量；未导出满足封装要求 |
| 用户界面 | `Render(path string) string` 输出 Markdown | gnoweb 直接渲染，零前端 |
| 测试 | `_test.gno` 单元测试为主 | 稳定 API；filetest 是内部工具，官方明示 API 不稳定 |
| 本地验证 | `gno fmt` / `gno lint` / `gno test` / `gnodev` | 官方三件套 |
| 部署 | `onyx-1` 测试网，`gnokey maketx addpkg` | 主网无水龙头，只能测试网 |
| 版本控制 | Git，公开仓库 | 硬性提交要求 |

### 不引入的东西（并说明为什么）

- **不加 `avl.Tree` / `gno.land/p/nt/avl`**：金库数量是个位数，`[]*Vault` 按索引导航足够；引入树只会增加依赖与出错面。
- **不加 GRC20**：v1 范围外（README §3）。
- **不做前端、不做 API 服务**：`Render` 就是界面。这是「用户吸引力 20%」的落点，也是一致性最强的方案。

---

## 4. 架构

### 4.1 文件划分

```
guardianvault/
├── gnomod.toml              # gno = "0.9"；module gno.land/r/<addr>/vault；private = true
├── guardianvault.gno        # 类型、状态、不变量、内部辅助函数（package vault）
├── vault.gno                # 10 个对外 crossing 函数
├── render.gno               # Render("") 索引 + Render("<id>") 详情 + 链上版本标记
├── payment.gno              # 收付款薄封装（唯一 import unsafe 的地方）
├── guardianvault_test.gno   # 测试；W4 扩至 README §7 的 14 条用例
├── scripts/deploy.sh        # onyx-1 部署 / 覆盖更新（含暂存目录与被拒原因注释）
├── README.md                # 英文版（投稿主文档）
├── README.zh-CN.md          # 中文版
└── OPEN-QUESTIONS.md        # 技术事实与决策记录
```

拆 4 个源码文件的理由：`payment.gno` 隔离 `unsafe`，让「唯一合法使用点」在评审时一眼可见；`vault.gno` 是状态机本体，短而完整，便于逐行核对；`guardianvault.gno` 只放数据与不变量。

`package` 名是 `vault` 而非 `guardianvault`，因为 `gno lint` 强制包名等于包路径最后一段；文件名保持 `guardianvault.gno` 不影响（Gno 不要求二者一致），它标的是「本项目的数据层」。部署形态（路径命名空间、`private` 与重部署、gpao 审批）见 README §10。

### 4.2 分层与调用方向

```
Render（只读：只读内存状态，不碰 banker，也拿不到调用者身份）
   ↑
对外 crossing 函数（vault.gno）—— 唯一鉴权点
   ↑
内部辅助（guardianvault.gno）：mustGet / requireOwner / validateGuardians / requireRecovering
   ↑
payment.gno —— 收：IsUserCall + OriginSend；付：RealmSend 即用即弃
```

规则：**鉴权只在 crossing 函数入口做一次**，内部辅助函数只做断言不做身份推导。这样「谁能干什么」集中在 8 个函数的开头，评审可逐条对照 README §3 的表格。

---

## 5. 数据结构

```gno
type VaultState int

const (
    ACTIVE VaultState = iota
    RECOVERING
)

// Vault 在 /r/ 声明，任何公开边界都不以指针形式返回
type Vault struct {
    ID           int
    Owner        address
    BackupAddr   address
    Guardians    []address
    Threshold    int
    WindowSecs   int64
    Balance      int64      // ugnot，内部记账

    State        VaultState
    Requestor    address
    RequestedAt  int64      // unix 秒，来自 time.Now().Unix()
    Votes        []address

    RecoveryCount   int
    LastRecoveredAt int64
}

var (
    vaults []*Vault   // 未导出；ID == 索引
)
```

### 5.1 为什么 `ID == 索引`

`vaults` 只增不删（`Execute` 不删除金库，只重置），所以 `vaults[id]` 恒成立，`mustGet` 只需一次边界检查。省掉一张 map，也省掉「map 与 slice 不一致」这类状态 bug。

### 5.2 不变量（写进注释，并用测试固定）

| # | 不变量 | 何时检查 |
|---|---|---|
| I1 | `sum(v.Balance) <= banker.GetCoin(realmAddr,"ugnot")` | 测试中（不能写成 `==`，见约束三） |
| I2 | `v.State == RECOVERING` ⟺ `v.RequestedAt > 0` | 测试中 |
| I3 | `ACTIVE` ⟹ `len(v.Votes) == 0` | 测试中 |
| I4 | `len(v.Votes) <= v.Threshold` 且 `Votes ⊆ Guardians` | 测试中 |
| I5 | `Guardians` 去重、长度 1–10；`1 <= Threshold <= len(Guardians)`（新建/改名单时） | 入口处强制 |
| I6 | `3600 <= WindowSecs <= 2592000` | 创建时强制 |

### 5.3 阈值为什么是参数，而不是公式

`Threshold` 由 owner 在创建 / 改名单时显式传入，合约只校验 `1 <= Threshold <= len(Guardians)`（名单已去重）。既不写死常量，也不按人数自动推导：

- **公式在关键配置上没有差异。** 多数派 `floor(n/2)+1`、`ceil(2n/3)`、`n-1` 在 n=3 上全部等于 2，而 2-of-3 是 Argent / Safe 的事实标准配置——公式在最有用的地方不产生任何收益。差异只在边缘：n=2 时多数派要求全票，任一守护人失联即永久死锁；n=5 时 `2/3 = 4`，门槛高到形同不可用。单一公式无法兼顾「抗串通」与「不能卡死」，而这个取舍取决于守护人是谁，只有 owner 知道。
- **阈值不单独可改。** 接口里没有 `SetThreshold`，阈值只能与名单在同一次调用（`CreateVault` / `SetGuardians`）中共同提交，因此不存在「名单改了、阈值停在旧值」的失配；去重后人数就是上界，入口强制 `Threshold <= n`，死锁在结构上不可能发生。唯一例外是 `AddGuardian`：它只**追加**、只让 n 变大而阈值原地不动，`Threshold <= n` 依然成立，只会让凑票更容易，所以允许它单独提交；删除方向必须与阈值一起走 `SetGuardians`（D9）。

取舍：`Threshold = 1` 且 n > 1 是合法的，语义上等于**单点信任**（单人即可发起 + 投票，只有窗口期内的否决权能拦）。不加强制下界，理由见 `OPEN-QUESTIONS.md` D8；README §3 如实标注这一点，不靠默认值假装安全。

### 5.4 窗口长度：参数、推荐值，以及 2026-11-27 的取值调整

窗口自始是**每库参数**，合约只校验 `3600 <= WindowSecs <= 2592000`（D2 / I6），代码里没有任何窗口常量。文档原先在示例和字段注释里把它写成「默认 72 小时」，这是措辞错误：接口要求调用方显式传入，不存在默认值。

2026-11-27 调整的是**文档推荐值、示例参数与演示数据**，由 72 小时改为 2 小时。**代码、区间、状态机零改动。**

| 项 | 改前 | 改后 |
|---|---|---|
| README 示例的 `-args` | `259200`（72h） | `7200`（2h） |
| 字段注释 | 「默认 72h」 | 「创建时由 owner 设定，无默认值」 |
| 演示金库 | #0 为 72h | 新增 #2 为 2h（#0 的窗口在创建时已定死，不可改，保留作 72h 对照） |
| `MinWindowSecs` / `MaxWindowSecs` | 3600 / 2592000 | **不变** |

理由：

1. **测试网阶段，这个参数的作用是让流程可观测，不是保护资产。** 恢复的终点是 `Execute`，它必须等窗口期满；onyx 不接受伪造时间，等待是真实的。72 小时意味着一次评审、一支演示视频都看不到移交那一步——而这是整个项目唯一值得展示的动作。
2. **下限 1 小时，取 2 小时是为录像留一档余量。** 贴着下限设 1 小时，一次重试或一次出块延迟就越界，只能重新发起再等一小时；2 小时把这种边界风险挡掉，仍然在看到结局的可接受范围内。
3. **主网不要照抄 2 小时。** 窗口的实质作用是给「钥匙还在手上」的主人留反应时间，而主人可能正在睡觉、出差或离线。主网建议 24–72 小时；2 小时只在「有人盯着演示」的前提下成立。

为什么不顺手把它固化进代码——两个方向都否掉：

- **不给 `CreateVault` 加默认值**（例如去掉 `windowSecs` 参数、内部取 2 小时）：金库的价值分级差别很大，演示用 2 小时、主网自用要 24 小时以上，焊死在接口里就把「每库自定」这个能力换掉了。
- **不把 `MinWindowSecs` 提到 7200**：那会禁掉合法的 1 小时配置，与 D2 已确认的口径（下限 1 小时）直接冲突，且测试会拒绝 3600 的边界用例。

因此本次不需要重新部署：链上代码与仓库 HEAD 字节一致（4 个 `.gno` 的 md5 已核对），覆盖部署反而会按 F21 清空现有金库数据。

---

## 6. 关键实现骨架

以下为草案，变量名与调用形式以装完工具链后的实测版本为准。

### 6.1 收款（payment.gno）

```gno
// 唯一的 unsafe 使用点：只读信封金额，不取身份。
func receivedUgnot(cur realm) int64 {
    if !cur.Previous().IsUserCall() {
        panic("payment must come from a direct EOA call")
    }
    return unsafe.OriginSend().AmountOf("ugnot")
}
```

### 6.2 付款（payment.gno）

```gno
func payUgnot(cur realm, to address, amount int64) {
    b := banker.NewBanker(banker.BankerTypeRealmSend, cur) // 即用即弃，不得外传
    b.SendCoins(cur.Address(), to, chain.NewCoins(chain.NewCoin("ugnot", amount)))
}
```

### 6.3 Deposit

```gno
func Deposit(cur realm, id int) {
    if !cur.IsCurrent() { panic("spoofed realm") }
    v := mustGet(id)
    amt := receivedUgnot(cur)          // 内含 IsUserCall 守卫
    if amt <= 0 { panic("no ugnot sent") }
    v.Balance += amt
}
```

### 6.4 Withdraw

```gno
func Withdraw(cur realm, id int, to address, amount int64) {
    if !cur.IsCurrent() { panic("spoofed realm") }
    v := mustGet(id)
    requireOwner(cur, v)
    if v.State != ACTIVE { panic("vault is not active") }
    if to == address("") { panic("recipient must not be zero address") }
    if amount <= 0 { panic("amount must be positive") }
    if amount > v.Balance { panic("insufficient balance") }
    v.Balance -= amount               // 先记账，再转账
    payUgnot(cur, to, amount)
}
```

### 6.5 AddGuardian（唯一允许单独改名单的入口）

```gno
func AddGuardian(cur realm, id int, guardian address) {
    if !cur.IsCurrent() { panic("spoofed realm") }
    v := mustGet(id)
    requireOwner(cur, v)
    if v.State != ACTIVE { panic("vault is not active") }
    if guardian == address("") { panic("guardian must not be zero address") }
    if v.isGuardian(guardian) { panic("already a guardian") }
    if len(v.Guardians) >= MaxGuardians { panic("guardian count would exceed 10") }
    v.Guardians = append(v.Guardians, guardian)   // 阈值不动
}
```

这是唯一不携带 `threshold` 的名单写入口，理由见 §5.3 与 `OPEN-QUESTIONS.md` D9：追加只让 N 变大，`threshold <= N` 不会被破坏；删除必须与阈值一起提交，所以没有对应的 `RemoveGuardian`。

### 6.6 Vote（身份派生的样板）

```gno
func Vote(cur realm, id int) {
    if !cur.IsCurrent() { panic("spoofed realm") }
    caller := cur.Previous().Address()   // 唯一身份来源，不接受地址参数
    v := mustGet(id)
    if v.State != RECOVERING { panic("vault not recovering") }
    if !v.isGuardian(caller) { panic("not a guardian") }
    if v.hasVoted(caller) { panic("already voted") }
    if len(v.Votes) >= v.Threshold { panic("enough votes already") }
    v.Votes = append(v.Votes, caller)
}
```

### 6.7 Execute（终态迁移）

```gno
func Execute(cur realm, id int) {
    if !cur.IsCurrent() { panic("spoofed realm") }
    v := mustGet(id)
    if v.State != RECOVERING { panic("vault not recovering") }
    if len(v.Votes) < v.Threshold { panic("threshold not reached") }

    now := time.Now().Unix()
    if now < v.RequestedAt+v.WindowSecs { panic("recovery window has not elapsed") }

    amt := v.Balance
    v.Balance = 0
    if amt > 0 { payUgnot(cur, v.BackupAddr, amt) }

    v.Owner = v.BackupAddr
    v.Guardians = nil
    v.Threshold = 0
    v.Votes = nil
    v.Requestor = address("")
    v.RequestedAt = 0
    v.State = ACTIVE
    v.RecoveryCount++
    v.LastRecoveredAt = now
}
```

顺序说明：取 `amt` → 归零 → 付款 → 改归属。任一步 panic 都会让整笔交易回滚，所以「先扣账后转账」不会留下半成品状态；选这个顺序是为了让金额只读一次、且付款时用的仍是旧 `BackupAddr`（后面才动 `Owner`，读起来不必回溯）。余额为零时跳过 `payUgnot`：零额转账没有意义，某些实现还会直接拒绝。

### 6.8 Render

```gno
func Render(path string) string {
    if path == "" { return renderIndex() }
    n, err := strconv.Atoi(path)
    if err != nil { return renderVaultNotFound(path) }
    return renderVault(n)
}
```

三个约束决定了这个签名：

1. **拿不到调用者。** `Render` 没有 `cur` 参数，无法知道浏览者是谁，因此「你能做什么」只能按角色列出（owner / guardian / anyone），不能给出个性化结论。这是 gnoweb 渲染函数的固有限制，不是取舍。
2. **不碰 banker。** 所有余额来自内部记账 `Vault.Balance`；链上只有 realm 地址的合计余额，无法按金库拆分（F2）。`Render` 因此是纯内存读取，不构造任何 banker。
3. **链接必须写绝对路径。** gnoweb 原样输出 markdown 的链接目标，相对路径 `0` 会被浏览器解析成 `/r/<addr>/0` 而 404；正确形式是 `/r/<addr>/vault:0`（F22）。

视图分两块：索引页给全景（几个金库、余额、状态、正在恢复的还剩多久），详情页给单库（资金、守护人及逐人投票、恢复剩余时间与到期时刻、按角色的可执行动作）。状态标签不直接用枚举值，而是 `Active` / `Recovering` / `Unprotected` —— 第三个专指「已被恢复过、守护人已清空」，避免把 `threshold 0 of 0` 展示给用户。

---

## 7. 测试策略

| 层 | 内容 | 工具 |
|---|---|---|
| 主 | **15 条 `_test.gno`**：README §7 的 14 条用例 + 1 条建库存款冒烟。`gno test -v` 可逐条核对 | `gno test` |
| 变异验证 | 去掉 `Vote` 的重复投票检查、`Execute` 的窗口检查与恢复计数、让取款付错金库余额 → 6 条测试立即失败，改回即全绿。**证明测试在检验行为，而不是复述实现** | 手工，2026-11-27 已做 |
| 跨金库 | `TestBalanceIsolation` 同时建两个不同 owner 的金库，断言各自余额独立、realm 合计 = 内部之和、付款只动被恢复的那一个 | `gno test` + `banker.NewReadonlyBanker()` |
| 二次恢复 | `TestSecondRecovery` 验证 `Execute` 的重置不是终态：新 owner 可重配名单与目标地址，第二轮仍走完整窗口 | `gno test` |
| 时间推进 | `testing.GetContext()` → 改 `Time` → `SetContext()`。不用 `SkipHeights`（会重建 Context 清掉调用者，F1） | `testing` |
| 存款构造 | `testing.IssueCoins(chain.PackageAddress(realmPath), …)` + `testing.SetOriginSend(…)` 两条同时设 | `testing`（F17） |
| 跨 realm 断言 | panic 必须用 `revive(func(){…})` 捕获，普通 `recover()` 跨不过 realm 边界 | `testing` |

### 7.1 三个踩过的坑（写测试时必须避开）

```gno
// ❌ 不能封装。SetRealm 把 override 绑定到「调用它的那一帧」
//    （context_testing.go 里按 m.NumFrames()-4 定位），封装后只作用于
//    helper 帧，返回即失效，cur.Previous() 退回成包自身 realm。
func asUser(addr address) { testing.SetRealm(testing.NewUserRealm(addr)) }

// ✅ 内联在需要生效的那一帧
testing.SetRealm(testing.NewUserRealm(alice))
Deposit(cross(cur), id)

// ❌ 不能用 cur.Address() 取 realm 地址：SetRealm 会把当前帧的 cur
//    改写成被切换的身份，此后 cur.Address() 拿到的是那个 EOA。
testing.IssueCoins(cur.Address(), coins)

// ✅ 从包路径派生
testing.IssueCoins(chain.PackageAddress(realmPath), coins)

// ⚠️ GetContext() 不返回 CurrentRealm（字段存在但从不填充），所以
//    SetOriginSend / SetHeight / SetContext 之后要重新 SetRealm。
```

时间推进本身仍可封装（它只读写 Context，不涉及帧）：

```gno
func advance(secs int64) {
    ctx := testing.GetContext()
    ctx.Time = ctx.Time.Add(time.Duration(secs) * time.Second)
    testing.SetContext(ctx)
}
```

---

## 8. 待拍板

| # | 问题 | 选项 | 我的倾向 |
|---|---|---|---|
| T1 | 工具链版本策略 | (a) 跟最新 release tag，钉死 (b) 跟 master | (a) 可复现，评委能跑起来 |
| T2 | 现在装工具链吗 | 装 / 等设计再定 | 装。A2 已清，剩下的都是编码细节，不装无法验证 |
| T3 | 文件拆分粒度 | 4 个源码文件（本文 §4.1）/ 单文件 | 4 个。`payment.gno` 隔离 unsafe 对评审是加分 |
