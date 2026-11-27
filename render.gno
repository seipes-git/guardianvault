package vault

import "strconv"

// CodeVersion is the on-chain code marker, used to confirm that a redeploy
// actually took effect.
const CodeVersion = "0.1.0"

// Render renders the gnoweb page for the given path.
//
// Parameters:
//   - path: Empty for the vault index, or a vault ID for the detail page.
//
// Returns:
//   - string: Markdown page.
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

// renderIndex renders the vault list page.
//
// Returns:
//   - string: Markdown page.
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

// versionLine renders the code version footer.
//
// Returns:
//   - string: Markdown line.
func versionLine() string {
	return "\n---\n\n_Live code: " + CodeVersion + "_\n"
}

// renderVault renders the detail page of one vault.
//
// Parameters:
//   - id: Vault identifier. Returns a not-found page if it is out of range.
//
// Returns:
//   - string: Markdown page.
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

// stateName returns the display name of a state.
//
// Parameters:
//   - s: State value.
//
// Returns:
//   - string: Display name.
func stateName(s VaultState) string {
	if s == ACTIVE {
		return "ACTIVE"
	}
	return "RECOVERING"
}

// windowText formats a duration in seconds, e.g. 72 hours or 1h 30m.
//
// Parameters:
//   - secs: Duration in seconds.
//
// Returns:
//   - string: Human-readable duration.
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

// shortAddr compresses an address to the g1abc…wxyz form.
//
// Parameters:
//   - a: Address to compress.
//
// Returns:
//   - string: Compressed address.
func shortAddr(a address) string {
	s := a.String()
	if len(s) <= 12 {
		return s
	}
	return s[:8] + "…" + s[len(s)-4:]
}
