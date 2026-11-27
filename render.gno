package vault

import "strconv"

// CodeVersion 是链上代码的版本标记，用于确认重新部署是否生效。
const CodeVersion = "0.1.0"

// Render 渲染 gnoweb 页面。path 为空返回索引页，为金库 ID 返回详情页。
func Render(path string) string {
	if path == "" {
		return renderIndex()
	}
	id, err := strconv.Atoi(path)
	if err != nil {
		return "# GuardianVault\n\nPath must be a vault ID, got `" + path + "`.\n"
	}
	return renderVault(id)
}

// renderIndex 生成金库列表页。
func renderIndex() string {
	out := "# GuardianVault\n\n"
	out += "A social-recovery vault: guardians can return your funds to the "
	out += "backup address you registered before losing your key — "
	out += "and can never send them anywhere else.\n\n"

	if len(vaults) == 0 {
		return out + "*No vaults yet.*\n" + versionLine()
	}

	out += "**Vaults:** " + strconv.Itoa(len(vaults)) + "\n\n"
	out += "| ID | Owner | Balance (ugnot) | State |\n"
	out += "| --- | --- | --- | --- |\n"
	for _, v := range vaults {
		out += "| [" + strconv.Itoa(v.ID) + "](" + strconv.Itoa(v.ID) + ") "
		out += "| `" + shortAddr(v.Owner) + "` "
		out += "| " + strconv.FormatInt(v.Balance, 10) + " "
		out += "| " + stateName(v.State) + " |\n"
	}
	return out + versionLine()
}

// versionLine 返回页面末尾的代码版本行。
func versionLine() string {
	return "\n---\n\n_Live code: " + CodeVersion + "_\n"
}

// renderVault 生成单个金库的详情页。
func renderVault(id int) string {
	if id < 0 || id >= len(vaults) {
		return "# Vault not found\n\nNo vault with ID " + strconv.Itoa(id) + ".\n"
	}
	v := vaults[id]

	out := "# Vault #" + strconv.Itoa(v.ID) + "\n\n"
	out += "| Field | Value |\n"
	out += "| --- | --- |\n"
	out += "| Owner | `" + v.Owner.String() + "` |\n"
	out += "| Backup address | `" + v.BackupAddr.String() + "` |\n"
	out += "| Balance | " + strconv.FormatInt(v.Balance, 10) + " ugnot |\n"
	out += "| State | " + stateName(v.State) + " |\n"
	out += "| Guardians | " + strconv.Itoa(len(v.Guardians)) + " |\n"
	out += "| Threshold | " + strconv.Itoa(v.Threshold) + " of " + strconv.Itoa(len(v.Guardians)) + " |\n"
	out += "| Recovery window | " + windowText(v.WindowSecs) + " |\n"
	out += "| Completed recoveries | " + strconv.Itoa(v.RecoveryCount) + " |\n"

	out += "\n## Guardians\n\n"
	for _, g := range v.Guardians {
		out += "- `" + g.String() + "`\n"
	}

	if v.State == RECOVERING {
		out += "\n## Recovery in progress\n\n"
		out += "| Field | Value |\n| --- | --- |\n"
		out += "| Requested by | `" + v.Requestor.String() + "` |\n"
		out += "| Votes | " + strconv.Itoa(len(v.Votes)) + " of " + strconv.Itoa(v.Threshold) + " required |\n"
	}

	return out
}

// stateName 返回状态的显示名称。
func stateName(s VaultState) string {
	if s == ACTIVE {
		return "ACTIVE"
	}
	return "RECOVERING"
}

// windowText 把秒数格式化为可读时长，如 72 hours、1h 30m。
func windowText(secs int64) string {
	h := secs / 3600
	m := (secs % 3600) / 60
	s := secs % 60

	if m == 0 && s == 0 {
		if h == 1 {
			return "1 hour"
		}
		return strconv.FormatInt(h, 10) + " hours"
	}

	out := strconv.FormatInt(h, 10) + "h"
	if m > 0 {
		out += " " + strconv.FormatInt(m, 10) + "m"
	}
	if s > 0 {
		out += " " + strconv.FormatInt(s, 10) + "s"
	}
	return out
}

// shortAddr 把地址压缩为 g1abc…wxyz 形式。
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
