#!/usr/bin/env bash
#
# ColdIQ — one-command installer & updater for AI coding agents.
#
# Connects the hosted ColdIQ MCP server (https://mcp.coldiq.com/mcp — search /
# enrich / verify / signals tools) and, where the agent supports them, the 17 GTM
# skills — into whichever agents you have: Claude Code, Cursor, Codex, Windsurf,
# Cline. Each agent signs in with your ColdIQ account (OAuth); no API key needed.
#
# Usage (install or update — safe to re-run):
#   curl -fsSL https://raw.githubusercontent.com/Cold-IQ/coldiq-marketplace-skills/main/install.sh | bash

set -uo pipefail

REPO="Cold-IQ/coldiq-marketplace-skills"
MARKETPLACE="coldiq"
PLUGIN="coldiq"
PLUGIN_REF="${PLUGIN}@${MARKETPLACE}"
MCP_URL="https://mcp.coldiq.com/mcp"

# --- pretty output ------------------------------------------------------------
if [ -t 1 ] && command -v tput >/dev/null 2>&1 && [ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]; then
  BOLD="$(tput bold)"; DIM="$(tput dim)"; RED="$(tput setaf 1)"
  GREEN="$(tput setaf 2)"; YELLOW="$(tput setaf 3)"; BLUE="$(tput setaf 4)"; RESET="$(tput sgr0)"
else
  BOLD=""; DIM=""; RED=""; GREEN=""; YELLOW=""; BLUE=""; RESET=""
fi
info()  { printf '%s\n' "${BLUE}›${RESET} $*"; }
ok()    { printf '%s\n' "${GREEN}✔${RESET} $*"; }
warn()  { printf '%s\n' "${YELLOW}⚠${RESET} $*"; }
err()   { printf '%s\n' "${RED}✗${RESET} $*" >&2; }
step()  { printf '\n%s\n' "${BOLD}$*${RESET}"; }

CONFIGURED=""   # human-readable list for the summary

printf '\n%s\n' "${BOLD}ColdIQ — installer for AI coding agents${RESET}"

# --- JSON tool (python3 preferred, node fallback) -----------------------------
JSON_TOOL=""
if command -v python3 >/dev/null 2>&1; then JSON_TOOL="python3"
elif command -v node >/dev/null 2>&1; then JSON_TOOL="node"; fi

# Merge the coldiq MCP server entry ($2, a JSON object — each agent names the
# URL field differently) into a {mcpServers:{...}} JSON config at $1, replacing
# any older coldiq entry (e.g. the retired `npx @coldiq/mcp` one) and preserving
# everything else. Writes atomically and chmod 600 (the file may hold other
# servers' credentials). Returns: 0 wrote · 1 no JSON tool · 3 the existing file
# isn't valid JSON object — left UNTOUCHED so we never clobber a user's other MCP
# servers; the caller warns them to add it manually.
write_json_mcp() {
  cfg="$1"; entry="$2"
  case "$JSON_TOOL" in
    python3)
      python3 - "$cfg" "$entry" <<'PY'
import json, sys, pathlib, os
cfg, entry = sys.argv[1], json.loads(sys.argv[2])
p = pathlib.Path(cfg)
d = {}
if p.exists():
    raw = p.read_text()
    if raw.strip():
        try:
            d = json.loads(raw)
        except Exception:
            sys.exit(3)            # don't overwrite an unparseable config
        if not isinstance(d, dict):
            sys.exit(3)
servers = d.get("mcpServers")
if not isinstance(servers, dict): servers = {}
servers["coldiq"] = entry
d["mcpServers"] = servers
p.parent.mkdir(parents=True, exist_ok=True)
tmp = str(p) + ".coldiq.tmp"
with open(tmp, "w") as f:
    f.write(json.dumps(d, indent=2) + "\n")
os.replace(tmp, str(p))            # atomic
try: os.chmod(str(p), 0o600)
except OSError: pass
PY
      ;;
    node)
      node -e '
const fs=require("fs"),path=require("path");
const [cfg,entry]=[process.argv[1],JSON.parse(process.argv[2])];
let d={};
if(fs.existsSync(cfg)){
  const raw=fs.readFileSync(cfg,"utf8");
  if(raw.trim()){
    try{ d=JSON.parse(raw); }catch(e){ process.exit(3); }   // dont overwrite unparseable
    if(typeof d!=="object"||d===null||Array.isArray(d)) process.exit(3);
  }
}
if(typeof d.mcpServers!=="object"||d.mcpServers===null)d.mcpServers={};
d.mcpServers.coldiq=entry;
fs.mkdirSync(path.dirname(cfg),{recursive:true});
const tmp=cfg+".coldiq.tmp";
fs.writeFileSync(tmp,JSON.stringify(d,null,2)+"\n");
fs.renameSync(tmp,cfg);                                      // atomic
try{ fs.chmodSync(cfg,0o600); }catch(e){}
' "$cfg" "$entry"
      ;;
    *) return 1 ;;
  esac
}

# Write the MCP config for an agent and report the outcome (dedups the call sites).
configure_mcp_json() {
  label="$1"; path="$2"; entry="$3"
  write_json_mcp "$path" "$entry"; rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "MCP server written to ${path/#$HOME/\~}"
  elif [ "$rc" -eq 3 ]; then
    warn "${path/#$HOME/\~} exists but isn't valid JSON — left it untouched."
    printf '%s\n' "  Add the coldiq server to its \"mcpServers\" block manually (see README)."
  else
    warn "No python3 or node found — couldn't write ${label} MCP config."
  fi
}

# Install skills into a skill-native agent via vercel-labs/skills.
install_skills() {
  agent="$1"
  command -v npx >/dev/null 2>&1 || { warn "npx not found — skipping ${agent} skills (install Node.js)."; return 1; }
  npx -y skills@latest add "$REPO" --agent "$agent" --global --yes >/dev/null 2>&1
}

# Upsert the canonical ColdIQ block into an AGENTS.md (Codex's only guidance
# channel — it has no skills loader). Marker-delimited so re-runs replace just
# our block and never clobber the user's own AGENTS.md content.
upsert_agents_md() {
  target="$1"
  command -v curl >/dev/null 2>&1 || return 1
  [ -n "$JSON_TOOL" ] || return 1
  tmp="$(mktemp "${TMPDIR:-/tmp}/coldiq-agents.XXXXXX")" || return 1
  if ! curl -fsSL "https://raw.githubusercontent.com/${REPO}/main/AGENTS.md" -o "$tmp" 2>/dev/null || [ ! -s "$tmp" ]; then
    rm -f "$tmp"; return 1
  fi
  case "$JSON_TOOL" in
    python3)
      python3 - "$tmp" "$target" <<'PY'
import sys, re, pathlib
block = open(sys.argv[1]).read().strip()
t = pathlib.Path(sys.argv[2])
existing = t.read_text() if t.exists() else ""
pat = re.compile(r"<!-- BEGIN COLDIQ -->.*?<!-- END COLDIQ -->", re.S)
if pat.search(existing):
    new = pat.sub(lambda _: block, existing)
elif existing.strip():
    new = existing.rstrip() + "\n\n" + block + "\n"
else:
    new = block + "\n"
t.parent.mkdir(parents=True, exist_ok=True)
t.write_text(new)
PY
      ;;
    node)
      node -e '
const fs=require("fs"),path=require("path");
const block=fs.readFileSync(process.argv[1],"utf8").trim();
const t=process.argv[2];
let e=fs.existsSync(t)?fs.readFileSync(t,"utf8"):"";
const pat=/<!-- BEGIN COLDIQ -->[\s\S]*?<!-- END COLDIQ -->/;
let out=pat.test(e)?e.replace(pat,block):(e.trim()?e.replace(/\s+$/,"")+"\n\n"+block+"\n":block+"\n");
fs.mkdirSync(path.dirname(t),{recursive:true});
fs.writeFileSync(t,out);
' "$tmp" "$target"
      ;;
    *) rm -f "$tmp"; return 1 ;;
  esac
  rm -f "$tmp"
}

# ============================================================================
# Detect which agents are present
# On `curl … | bash`, bash reads this script from the same stdin that it gives to child
# processes. A child that reads stdin (the skills CLI does) ate the rest of the script, so the
# agents after it were skipped with exit code 0. The group makes bash read the full script first,
# and `</dev/null` at its end gives the children an empty stdin.
{
# ============================================================================
HAS_CLAUDE=false;  command -v claude  >/dev/null 2>&1 && HAS_CLAUDE=true
HAS_CURSOR=false;  { command -v cursor >/dev/null 2>&1 || [ -d "$HOME/.cursor" ]; } && HAS_CURSOR=true
HAS_CODEX=false;   { command -v codex  >/dev/null 2>&1 || [ -d "$HOME/.codex" ];  } && HAS_CODEX=true
HAS_WINDSURF=false; [ -d "$HOME/.codeium/windsurf" ] && HAS_WINDSURF=true
# Cline lives in VS Code globalStorage (platform-specific best-effort).
CLINE_DIR=""
for base in "$HOME/Library/Application Support/Code/User/globalStorage" \
            "$HOME/.config/Code/User/globalStorage" \
            "${APPDATA:-}/Code/User/globalStorage"; do
  [ -n "$base" ] && [ -d "$base/saoudrizwan.claude-dev" ] && { CLINE_DIR="$base/saoudrizwan.claude-dev/settings"; break; }
done
HAS_CLINE=false; [ -n "$CLINE_DIR" ] && HAS_CLINE=true

if ! $HAS_CLAUDE && ! $HAS_CURSOR && ! $HAS_CODEX && ! $HAS_WINDSURF && ! $HAS_CLINE; then
  err "No supported agent detected (Claude Code, Cursor, Codex, Windsurf, Cline)."
  printf '%s\n' "  Install one, then re-run. Docs: https://coldiq.com/marketplace"
  exit 1
fi

# The hosted MCP signs in with OAuth. A key passed the old way is not used.
if [ -n "${COLDIQ_API_KEY:-}" ] || [ -n "${1:-}" ]; then
  info "An API key is no longer needed — each agent signs in with your ColdIQ account."
fi

# ============================================================================
# Claude Code — native plugin (skills + hosted MCP), via the plugin system
# ============================================================================
if $HAS_CLAUDE; then
  step "Claude Code"
  if claude plugin marketplace list --json 2>/dev/null | grep -q "\"name\": *\"${MARKETPLACE}\""; then
    claude plugin marketplace update "$MARKETPLACE" >/dev/null 2>&1 || true
  else
    claude plugin marketplace add "$REPO" >/dev/null 2>&1 || true
  fi
  # Enable startup auto-update (third-party marketplaces default to off).
  settings="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  if [ -f "$settings" ]; then
    case "$JSON_TOOL" in
      python3)
        python3 - "$settings" "$MARKETPLACE" >/dev/null 2>&1 <<'PY' || true
import json,sys,os
try:
    p,name=sys.argv[1],sys.argv[2]; d=json.load(open(p))
    mk=d.get("extraKnownMarketplaces",{})
    if name in mk:
        mk[name]["autoUpdate"]=True
        tmp=p+".coldiq.tmp"; open(tmp,"w").write(json.dumps(d,indent=2)); os.replace(tmp,p)
except Exception: pass
PY
        ;;
      node)
        node -e '
const fs=require("fs");const [p,name]=[process.argv[1],process.argv[2]];
try{const d=JSON.parse(fs.readFileSync(p,"utf8"));
  if(d.extraKnownMarketplaces&&d.extraKnownMarketplaces[name]){
    d.extraKnownMarketplaces[name].autoUpdate=true;
    const tmp=p+".coldiq.tmp";fs.writeFileSync(tmp,JSON.stringify(d,null,2));fs.renameSync(tmp,p);}
}catch(e){}
' "$settings" "$MARKETPLACE" >/dev/null 2>&1 || true
        ;;
    esac
  fi
  if claude plugin list --json 2>/dev/null | grep -q "\"id\": *\"${PLUGIN_REF}\""; then
    claude plugin update "$PLUGIN_REF" >/dev/null 2>&1 || true
    ok "Plugin up to date (skills + MCP)."
  else
    if claude plugin install "$PLUGIN_REF" --scope user >/dev/null 2>&1; then
      ok "Plugin installed (17 skills + MCP)."
    else
      warn "Plugin install failed — run: claude plugin install ${PLUGIN_REF}"
    fi
  fi
  # The plugin now carries the MCP server. Drop a standalone user-scope server
  # that still runs the retired `npx @coldiq/mcp` package.
  if claude mcp get coldiq 2>/dev/null | grep -q '@coldiq/mcp'; then
    if claude mcp remove coldiq --scope user >/dev/null 2>&1; then
      ok "Removed the retired @coldiq/mcp server (the plugin replaces it)."
    else
      warn "Remove the retired server manually: claude mcp remove coldiq"
    fi
  fi
  CONFIGURED="${CONFIGURED}\n  • ${BOLD}Claude Code${RESET}: 17 skills + MCP (restart, then /mcp → plugin:coldiq:coldiq → Authenticate)"
fi

# ============================================================================
# Cursor — native Skills (SKILL.md) + MCP via ~/.cursor/mcp.json
# ============================================================================
if $HAS_CURSOR; then
  step "Cursor"
  configure_mcp_json Cursor "$HOME/.cursor/mcp.json" "{\"url\":\"${MCP_URL}\"}"
  if install_skills cursor; then ok "skills installed (~/.agents/skills — Cursor reads this)"; fi
  CONFIGURED="${CONFIGURED}\n  • ${BOLD}Cursor${RESET}: skills + MCP (enable the server in Settings → MCP, then sign in)"
fi

# ============================================================================
# Codex — MCP via `codex mcp add` (TOML); no native skills loader → AGENTS.md
# ============================================================================
if $HAS_CODEX; then
  step "Codex"
  codex_toml="${CODEX_HOME:-$HOME/.codex}/config.toml"
  codex_done=false
  if command -v codex >/dev/null 2>&1; then
    if codex mcp get coldiq 2>/dev/null | grep -qF "$MCP_URL"; then
      codex_done=true; ok "MCP server already configured in ~/.codex/config.toml"
    else
      # Replace an older coldiq entry (the retired `npx @coldiq/mcp` one).
      codex mcp remove coldiq >/dev/null 2>&1 || true
      # `codex mcp add --url` starts the OAuth sign-in when the server offers it,
      # so its output (the sign-in link) stays visible.
      codex mcp add coldiq --url "$MCP_URL" || true
      if codex mcp get coldiq 2>/dev/null | grep -qF "$MCP_URL"; then
        codex_done=true; ok "MCP server added to ~/.codex/config.toml (sign in later with: codex mcp login coldiq)"
      fi
    fi
  fi
  if ! $codex_done; then
    warn "Couldn't run 'codex mcp add' — add this to ~/.codex/config.toml manually, then run 'codex mcp login coldiq':"
    printf '%s\n' "    ${DIM}[mcp_servers.coldiq]${RESET}"
    printf '%s\n' "    ${DIM}url = \"${MCP_URL}\"${RESET}"
  fi
  if upsert_agents_md "${CODEX_HOME:-$HOME/.codex}/AGENTS.md"; then
    ok "ColdIQ guidance + skill instructions added to ~/.codex/AGENTS.md"
  fi
  CONFIGURED="${CONFIGURED}\n  • ${BOLD}Codex${RESET}: MCP tools + skills via list_skills (AGENTS.md guidance)"
fi

# ============================================================================
# Windsurf — MCP via ~/.codeium/windsurf/mcp_config.json
# ============================================================================
if $HAS_WINDSURF; then
  step "Windsurf"
  configure_mcp_json Windsurf "$HOME/.codeium/windsurf/mcp_config.json" "{\"serverUrl\":\"${MCP_URL}\"}"
  CONFIGURED="${CONFIGURED}\n  • ${BOLD}Windsurf${RESET}: MCP tools + skills via list_skills (refresh MCP servers in Cascade)"
fi

# ============================================================================
# Cline — MCP via VS Code globalStorage cline_mcp_settings.json
# ============================================================================
if $HAS_CLINE; then
  step "Cline"
  configure_mcp_json Cline "$CLINE_DIR/cline_mcp_settings.json" "{\"type\":\"streamableHttp\",\"url\":\"${MCP_URL}\"}"
  CONFIGURED="${CONFIGURED}\n  • ${BOLD}Cline${RESET}: MCP tools + skills via list_skills"
fi

# ============================================================================
# Summary
# ============================================================================
printf '\n%s\n' "${GREEN}${BOLD}ColdIQ is ready.${RESET}"
printf '%b\n' "$CONFIGURED"
printf '\n%s\n' "  ${DIM}Hosted MCP ${MCP_URL} — sign in with your ColdIQ account the first time each agent connects.${RESET}"
printf '%s\n' "  ${DIM}Re-run this command any time to update.${RESET}"
printf '\n'
} </dev/null
