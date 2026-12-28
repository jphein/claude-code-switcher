#!/usr/bin/env bash
# cc — Claude Code backend & model switcher
# Commands: teams | teamclaude [--mitm] | direct | bedrock | vertex | foundry | ollama [MODEL] | opus | opus45 | sonnet | sonnet45 | haiku | check | status | setup-* | help
# Flags, anywhere in the arguments: --json (one JSON object on stdout, the human text on stderr) and --dry-run (a
# command that writes runs against a sandbox and reports what it would change, by name only; nothing else is written).
CC_VERSION=1.1.0

CONFIG_DIR="${HOME}/.config/claude-code"
ACTIVE_FILE="${CONFIG_DIR}/active-backend"
ENV_FILE="${CONFIG_DIR}/env.sh"
SETTINGS="${HOME}/.claude/settings.json"
# The model choice is per host (row 1c891223): one line in the config dir, never ~/.claude/settings.json, which is
# tracked in claude-config and shared by every host. Claude Code reads ~/.claude/settings.local.json only as the
# project-local file of a session rooted at ~, so that file cannot carry it either. env.sh and the claude wrappers
# export the line as ANTHROPIC_MODEL, which outranks settings.json (and yields to --model and /model).
MODEL_FILE="${CONFIG_DIR}/model"
GCLOUD=$(command -v gcloud 2>/dev/null || echo "${HOME}/google-cloud-sdk/bin/gcloud")
CC_REAL_CONFIG_DIR=$CONFIG_DIR   # account paths resolve here, also in a dry run

# ── Global flags ──────────────────────────────────────────────────────────────
# --json and --dry-run are taken out wherever they stand, so a subcommand's own arguments keep their places
# (cc teamclaude --dry-run --mitm is cc teamclaude --mitm, dry).
CC_JSON=0; CC_DRY=0; _cc_args=()
for _a in "$@"; do
  case "$_a" in
    --json) CC_JSON=1 ;;
    --dry-run) CC_DRY=1 ;;
    *) _cc_args+=("$_a") ;;
  esac
done
set -- "${_cc_args[@]}"
CMD="${1:-status}"

# Which commands take which flag. Writers: every switch. Read-only: status, version, account (list), usage (its own
# --json). Anything else (setup-* prompt and write keys; check/scan may bill) refuses the flag it cannot honour.
# All of this runs before anything is written (xreview #15 r1 #5).
case "$CMD" in
  teams|direct|bedrock|vertex|foundry|teamclaude|ollama|opus|opus45|sonnet|sonnet45|haiku) _cc_writes=1 ;;
  account) [[ -n "${2:-}" ]] && _cc_writes=1 || _cc_writes=0 ;;
  status|version|usage) _cc_writes=0 ;;
  *) _cc_writes=x ;;
esac
if [[ $CC_JSON -eq 1 && ( $_cc_writes == x || $CMD == account && $_cc_writes -eq 0 ) ]]; then
  echo "cc: --json is not supported for '${CMD}' (status, version, usage and the switch commands take it)" >&2; exit 2
fi
if [[ $CC_DRY -eq 1 && ( $_cc_writes == x || $CMD == usage ) ]]; then
  echo "cc: --dry-run is not supported for '${CMD}' (the switch commands, teamclaude, ollama and account NAME take it)" >&2; exit 2
fi
_cc_dry_asked=$CC_DRY
[[ $CC_DRY -eq 1 && $_cc_writes == 1 ]] || CC_DRY=0   # on a read-only command a dry run is the command itself
_cc_failed=0                                         # set by any write that fails; the run then exits 1, no JSON
# Any --dry-run writes nothing outside a sandbox, not even this dir, on a read-only command too (xreview #15 r2 #2). A
# read-only command (status, version, usage, the account listing) never makes it either, and a command that writes
# stops here when it cannot be made, before anything reports success (xreview #15 r9 #2).
if [[ $_cc_dry_asked -ne 1 && $_cc_writes != 0 ]]; then
  mkdir -p "$CONFIG_DIR" 2>/dev/null || { echo "cc: cannot make ${CONFIG_DIR}" >&2; exit 1; }
fi

# ── Model IDs per provider ───────────────────────────────────────────────────
_opus_model() {
  case "${1:-direct}" in
    bedrock) echo "us.anthropic.claude-opus-5-5" ;;  # Invoke API cross-region inference profile
    vertex)  echo "claude-opus-5-5" ;;
    *)       echo "claude-opus-5-5" ;;   # direct, foundry
  esac
}

_opus45_model() {
  case "${1:-direct}" in
    bedrock) echo "us.anthropic.claude-opus-4-5-20251101-v1:0" ;;
    vertex)  echo "claude-opus-4-5@20251101" ;;
    *)       echo "claude-opus-4-5-20251101" ;;  # direct, foundry
  esac
}

_sonnet_model() {
  case "${1:-direct}" in
    bedrock) echo "us.anthropic.claude-sonnet-5-5" ;;
    vertex)  echo "claude-sonnet-5-5" ;;
    *)       echo "claude-sonnet-5-5" ;;  # direct, foundry
  esac
}

_sonnet45_model() {
  case "${1:-direct}" in
    bedrock) echo "us.anthropic.claude-sonnet-4-5-20250929-v1:0" ;;
    vertex)  echo "claude-sonnet-4-5@20250929" ;;
    *)       echo "claude-sonnet-4-5-20250929" ;;  # direct, foundry
  esac
}

_haiku_model() {
  case "${1:-direct}" in
    bedrock) echo "us.anthropic.claude-haiku-5-5" ;;
    vertex)  echo "claude-haiku-5-5" ;;
    *)       echo "claude-haiku-5-5" ;;  # direct, foundry
  esac
}

# ── Ollama config helpers ─────────────────────────────────────────────────────
_ollama_env() { echo "${CONFIG_DIR}/ollama.env"; }

_ollama_var() {
  local key="$1" default="${2:-}"
  local env_file; env_file=$(_ollama_env)
  if [[ -f "$env_file" ]]; then
    local val
    val=$(sed -n "s/^export *${key}=[\"']*\([^\"']*\)[\"']*/\1/p" "$env_file" | tail -1)
    [[ -n "$val" ]] && echo "$val" && return
  fi
  echo "$default"
}

# _url_shown URL: the URL as it may be printed: its scheme and host only. user:password@, the path (a proxy's secret
# prefix: xreview #15 r12 #2), the query and the fragment can each carry a credential (r3 #5), so none is shown; a
# path is marked "/...", and a URL whose host cannot be told apart safely is shown as "(hidden)". env.sh gets it whole.
_url_shown() {
  local u="${1%%[?#]*}" pre=""
  # Only a LEADING scheme:// or bare // is kept (xreview #15 r4 #1, r5 #1): a // later in the path is not a prefix, so
  # a scheme-less u:pw@host/a//b is hidden too.
  if [[ $u =~ ^([A-Za-z][A-Za-z0-9+.-]*:)?// ]]; then pre="${BASH_REMATCH[0]}"; u="${u#"$pre"}"; fi
  # The authority is split from the path FIRST (xreview #15 r13 #1: an @ in a path made the last-@ rule promote the
  # path into the shown host). An @ in the path makes the split ambiguous (a password with a raw /), so the whole URL
  # is hidden; so is any host that is not a plain name, IPv4 or [IPv6], with an optional port. In doubt, nothing shown.
  local auth="${u%%/*}" path ui="" re='^([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(:[0-9]{1,5})?$'
  path="${u#"$auth"}"
  if [[ $path == *@* ]]; then printf '%s(hidden)\n' "$pre"; return; fi
  if [[ $auth == *@* ]]; then ui="***@"; auth="${auth##*@}"; fi
  [[ $auth =~ $re ]] || { printf '%s(hidden)\n' "$pre"; return; }
  printf '%s%s%s%s\n' "$pre" "$ui" "$auth" "${path:+/...}"
}

_ollama_default_model()  { _ollama_var OLLAMA_MODEL "qwen3-coder"; }
_ollama_url()            { _ollama_var OLLAMA_URL "http://localhost:11434"; }
_ollama_opus_model()     { _ollama_var OLLAMA_OPUS_MODEL "$(_ollama_default_model)"; }
_ollama_sonnet_model()   { _ollama_var OLLAMA_SONNET_MODEL "$(_ollama_default_model)"; }
_ollama_haiku_model()    { _ollama_var OLLAMA_HAIKU_MODEL "$(_ollama_default_model)"; }

# ── Helpers ───────────────────────────────────────────────────────────────────
_active() { cat "$ACTIVE_FILE" 2>/dev/null || echo "direct"; }

# A model id cc will write to the model file: every provider's shape (claude-opus-5-5, us.anthropic.claude-opus-5-5,
# claude-opus-4-5@20251101, an Ollama name such as deepseek-r1:70b or library/qwen3) and an optional [1m]; at most 128
# characters. The readers (env.sh, the wrappers) accept the same alphabet and nothing else, so no shell text rides in.
_cc_model_id_ok() {
  [[ ${#1} -le 128 && "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._:@/-]*(\[1m\])?$ ]]
}

# The host's model: the model file when it holds a valid id, else what settings.json says (a host that has not run a
# model command since row 1c891223), else unknown.
_current_model() {
  local m=""
  [[ -f "$MODEL_FILE" ]] && IFS= read -r m < "$MODEL_FILE" 2>/dev/null
  if [[ -n "$m" ]] && _cc_model_id_ok "$m"; then echo "$m"; return; fi
  CC_SETTINGS="$SETTINGS" python3 -c '
import json, os
print(json.load(open(os.environ["CC_SETTINGS"]))["model"])' 2>/dev/null || echo "unknown"
}

_set_model() {
  local model="$1" tmp
  if ! _cc_model_id_ok "$model"; then
    echo "  ✗ not a model id: not written" >&2; _cc_failed=1; return 1
  fi
  # a private temp file in the same directory, then rename: a reader never sees half a line, and a link at the
  # model file's path is replaced, never written through
  # An INT or TERM between the mktemp and the rename removes the temp file (xreview PR 17 r1 #2). A real run sets no
  # other INT/TERM trap, so these are cleared after; a dry run keeps its own (its sandbox goes on exit, temp file too).
  # The name is chosen before the file exists (xreview PR 17 r2 #1: with mktemp, a signal between its create and the
  # assignment left a file the trap could not name). noclobber makes the create exclusive (O_EXCL): a name already
  # taken fails the write, never reuses that file.
  local ok=0
  tmp="$CONFIG_DIR/.model.$$.$RANDOM$RANDOM"
  [[ $CC_DRY -eq 1 ]] || trap 'rm -f -- "$tmp"; exit 130' INT TERM
  # Created empty first, exclusively; once it is ours, any later failure (the write itself included: ENOSPC, EFBIG)
  # removes it (xreview PR 17 r3). A create that fails touched nothing, so nothing is removed then.
  if mkdir -p -- "$CONFIG_DIR" && ( set -C; : > "$tmp" ); then
    if printf '%s\n' "$model" >| "$tmp" && chmod 644 -- "$tmp" && mv -fT -- "$tmp" "$MODEL_FILE"; then ok=1
    else rm -f -- "$tmp"; fi
  fi
  [[ $CC_DRY -eq 1 ]] || trap - INT TERM
  if [[ $ok -eq 1 ]]; then
    echo "  ✓ model → ${model} (this host only: ${MODEL_FILE})"
  else
    echo "  ✗ could not write the model to ${MODEL_FILE}" >&2
    _cc_failed=1; return 1
  fi
  # An env.sh from before row 1c891223 has no line that reads the model file, and a shell or wrapper that sources it
  # would not see the change. Say so; a model command never rewrites env.sh (a provider command does).
  if [[ -f "$ENV_FILE" ]] && ! grep -q '^# cc-model-file-1$' "$ENV_FILE" 2>/dev/null; then
    echo "  ⚠ ${ENV_FILE} does not read the model file yet: run cc $(_active) once to refresh it" >&2
  fi
}

_write_env() {
  local provider="$1" body
  # The body is built first, then written by one checked printf (xreview #15 r3 #1): a group redirected to the file
  # returns its LAST line's status, so an earlier failed write (ENOSPC, EFBIG) went unseen. A body whose sources could
  # not be read is not written at all, and the env.sh already there stays.
  if ! body=$(_env_body "$provider"); then _cc_failed=1; return 1; fi
  # a write that failed leaves the file's mode alone too (a read-only env.sh stays read-only)
  printf '%s\n' "$body" > "$ENV_FILE" || { _cc_failed=1; return 1; }
  chmod 600 "$ENV_FILE" 2>/dev/null || _cc_failed=1
}

# _env_body PROVIDER: env.sh's text on stdout; status 1 when a file it needs could not be read. It runs in a command
# substitution, so it reports failure by its status, never through _cc_failed.
_env_body() {
  local provider="$1" bad=0
  {
    echo "# Claude Code active backend: ${provider} ($(date '+%Y-%m-%d %H:%M'))"
    echo "unset CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN"
    echo "unset ANTHROPIC_FOUNDRY_RESOURCE ANTHROPIC_FOUNDRY_BASE_URL ANTHROPIC_FOUNDRY_API_KEY"
    echo "unset ANTHROPIC_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL"
    # The host's model (row 1c891223), read when env.sh is sourced, so a model command needs no env.sh rewrite. The
    # rule is _cc_model_id_ok's, exactly (xreview PR 17 r2 #2): an alphanumeric, then [A-Za-z0-9._:@/-], then at most
    # one [1m] suffix, at most 128 in all. Anything else leaves ANTHROPIC_MODEL unset.
    printf '%s\n' '# cc-model-file-1' \
      '_cc_m=$(head -n 1 "$HOME/.config/claude-code/model" 2>/dev/null); _cc_b=${_cc_m%\[1m\]}' \
      'case $_cc_b in ""|[!A-Za-z0-9]*|*[!A-Za-z0-9._:@/-]*) ;; *) if [ ${#_cc_m} -le 128 ]; then export ANTHROPIC_MODEL="$_cc_m"; fi ;; esac' \
      'unset _cc_m _cc_b'
    echo "unset CLAUDE_CONFIG_DIR"
    echo "unset HTTPS_PROXY HTTP_PROXY https_proxy http_proxy NODE_EXTRA_CA_CERTS"
    echo "export CLAUDE_CODE_DISABLE_TERMINAL_TITLE=1  # Let shell set title (for hostname-in-title)"
    case "$provider" in
      bedrock)
        echo "export CLAUDE_CODE_USE_BEDROCK=1"
        echo "export AWS_REGION=us-west-1"
        ;;
      vertex)
        local proj
        # A dry run never runs gcloud (xreview #15 r3 #2): gcloud writes logs and caches under its own config dir,
        # outside the sandbox. The dry-run report shows names only, so the project's value is not needed there.
        if [[ $CC_DRY -eq 1 ]]; then proj="YOUR_PROJECT"
        else proj=$("$GCLOUD" config get-value project 2>/dev/null || echo "YOUR_PROJECT"); fi
        echo "export CLAUDE_CODE_USE_VERTEX=1"
        echo "export CLOUD_ML_REGION=us-east5"
        echo "export ANTHROPIC_VERTEX_PROJECT_ID=${proj}"
        ;;
      foundry)
        # Azure AI Foundry — use official CLAUDE_CODE_USE_FOUNDRY mode. foundry.env is read as data, never sourced
        # (xreview #15 r1 #3): sourcing ran whatever the file held, in this process and in a dry run. A value in the
        # file wins over the same variable already in the environment, as it did when the file was sourced.
        local f_res f_url f_key
        if [[ -f "${CONFIG_DIR}/foundry.env" && ! -r "${CONFIG_DIR}/foundry.env" ]]; then
          echo "cc: foundry.env is not readable" >&2; bad=1
        fi
        f_res=$(_foundry_get ANTHROPIC_FOUNDRY_RESOURCE); f_res=${f_res:-${ANTHROPIC_FOUNDRY_RESOURCE:-}}
        # setup-foundry saves a URL as ANTHROPIC_FOUNDRY_BASE_URL; AZURE_FOUNDRY_ENDPOINT is the older name
        f_url=$(_foundry_get ANTHROPIC_FOUNDRY_BASE_URL); [[ -n "$f_url" ]] || f_url=$(_foundry_get AZURE_FOUNDRY_ENDPOINT)
        f_url=${f_url:-${ANTHROPIC_FOUNDRY_BASE_URL:-${AZURE_FOUNDRY_ENDPOINT:-}}}
        f_key=$(_foundry_get ANTHROPIC_FOUNDRY_API_KEY); [[ -n "$f_key" ]] || f_key=$(_foundry_get AZURE_ANTHROPIC_API_KEY)
        f_key=${f_key:-${ANTHROPIC_FOUNDRY_API_KEY:-${AZURE_ANTHROPIC_API_KEY:-}}}
        echo "export CLAUDE_CODE_USE_FOUNDRY=1"
        if [[ -n "$f_res" ]]; then
          printf 'export ANTHROPIC_FOUNDRY_RESOURCE=%q\n' "$f_res"
        elif [[ -n "$f_url" ]]; then
          printf 'export ANTHROPIC_FOUNDRY_BASE_URL=%q\n' "$f_url"
        fi
        # no key is a supported setup (Entra ID / Azure AD): an absent key is not a failure (xreview #15 r2 #1)
        if [[ -n "$f_key" ]]; then printf 'export ANTHROPIC_FOUNDRY_API_KEY=%q\n' "$f_key"; fi
        ;;
      direct)
        # Source saved API key if available
        local direct_env="${CONFIG_DIR}/direct.env"
        if [[ -f "$direct_env" ]]; then
          cat "$direct_env" || bad=1   # an unreadable key file fails the switch, not a keyless env.sh
        fi
        ;;
      teams)
        # OAuth-based Claude Teams — clear API key so Claude Code uses browser login
        echo "unset ANTHROPIC_API_KEY"
        ;;
      teamclaude|teamclaude-mitm)
        # Local teamclaude proxy (multi-account Teams multiplexer on :3456)
        # teamclaude = normal reverse-proxy (ANTHROPIC_BASE_URL)
        # teamclaude-mitm = MITM forward-proxy (HTTPS_PROXY + CA cert)
        local tc_mitm=""
        [[ "$provider" == "teamclaude-mitm" ]] && tc_mitm="--mitm"
        local tc_env="${CONFIG_DIR}/teamclaude.env" tc_clean
        if command -v teamclaude &>/dev/null; then
          # The CLI's output is data: only allowlisted values are read from it (_tc_env_lines). Its stderr is
          # dropped, not relayed, so a diagnostic that names a proxy URL or key never reaches the terminal.
          # A dry run runs this too, and it is the only outside command a dry run runs: `teamclaude env` only reads
          # (envCommand → loadConfig, a readFile; teamclaude src/index.js), and its output is what makes the plan true.
          local tc_raw tc_rc
          tc_raw=$(teamclaude env $tc_mitm 2>/dev/null); tc_rc=$?
          tc_clean=$(printf '%s\n' "$tc_raw" | _tc_env_lines "$tc_mitm")
          [[ $tc_rc -ne 0 ]] && echo "# WARNING: teamclaude env exited ${tc_rc}; this is the fixed loopback form"
          printf '%s\n' "$tc_clean"
          if [[ $tc_rc -eq 0 ]]; then
            _tc_cache_write "$tc_env" "$tc_clean" || :
          elif [[ -f "$tc_env" ]]; then   # kept for the next run, but only its cleaned form (an older cc cached raw output)
            _tc_cache_write "$tc_env" "$(_tc_env_lines "$tc_mitm" < "$tc_env")" || :
          fi
        elif [[ -f "$tc_env" ]]; then
          # The cache is read through the same allowlist, and what is kept on disk is only that cleaned form
          # (xreview PR 13 r1): a hostile or older cache never stays as it was.
          tc_clean=$(_tc_env_lines "$tc_mitm" < "$tc_env")
          printf '%s\n' "$tc_clean"
          _tc_cache_write "$tc_env" "$tc_clean" || :
        else
          echo "# WARNING: teamclaude CLI not found and ${tc_env} missing"
          echo "# Install: cd ~/Projects/teamclaude && npm link"
          echo "# Then: cc setup-teamclaude"
          _tc_env_lines "$tc_mitm" < /dev/null   # the fixed block and its unsets still apply (xreview PR 11 r4)
        fi
        ;;
      ollama)
        # Local Ollama — Anthropic-compatible API (requires Ollama v0.14+)
        # an ollama.env that cannot be read fails the switch; its readers would quietly use the defaults (xreview #15 r4 #3)
        if [[ -f "$(_ollama_env)" && ! -r "$(_ollama_env)" ]]; then echo "cc: ollama.env is not readable" >&2; bad=1; fi
        local url; url=$(_ollama_url)
        echo "unset ANTHROPIC_API_KEY"
        echo "export ANTHROPIC_BASE_URL=${url}"
        echo "export ANTHROPIC_AUTH_TOKEN=ollama"
        # ANTHROPIC_MODEL comes from the model file (the reader above): cc ollama writes its model there, and a later
        # cc sonnet must win over it (xreview PR 17 r1 #1)
        echo "export ANTHROPIC_DEFAULT_OPUS_MODEL=$(_ollama_opus_model)"
        echo "export ANTHROPIC_DEFAULT_SONNET_MODEL=$(_ollama_sonnet_model)"
        echo "export ANTHROPIC_DEFAULT_HAIKU_MODEL=$(_ollama_haiku_model)"
        ;;
    esac
  }
  return $bad
}

# _foundry_get NAME: the value of NAME in foundry.env, read as data (`[export ]NAME=value`, the value optionally in one
# pair of quotes, the last assignment winning). A value is kept only when it is a plain token (letters, digits and
# . _ : / + = ~ % @ ? & , -); anything else is skipped with a warning that names the variable, never the value.
_foundry_get() {
  local want=$1 file="${CONFIG_DIR}/foundry.env" line val out=""
  local re_line='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
  local re_dq='^"(.*)"$' re_sq="^'(.*)'\$" re_ok='^[A-Za-z0-9._:/+=~%@?&,-]{1,1024}$'
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ $re_line ]] || continue
    [[ "${BASH_REMATCH[2]}" == "$want" ]] || continue
    val=${BASH_REMATCH[3]}
    val=${val%"${val##*[![:space:]]}"}
    if [[ "$val" =~ $re_dq || "$val" =~ $re_sq ]]; then val=${BASH_REMATCH[1]}; fi
    if [[ "$val" =~ $re_ok ]]; then out=$val
    else echo "cc: foundry.env: ${want} is not a plain value; skipped" >&2; out=""; fi
  done < "$file"
  printf '%s' "$out"
}

# Remote teamclaude (2026-10-02 to 2026-11-20): cc used to rewrite the loopback URL to
# scheme://TC_KEY@TC_REMOTE from ${CONFIG_DIR}/teamclaude-remote.env, which put a proxy client key
# in env.sh and so in every process env (katana leak 2026-11-17). Since 2026-11-06 every client
# host runs its own forwarder on 127.0.0.1:3456 that holds its key in a 0600 file, so env.sh keeps
# the loopback form and never carries a key or any URL userinfo. A remote.env left on a host is
# ignored except TC_CA (a CA bundle path, not a secret), and env.sh says so.
#
# _tc_env_lines MITM_FLAG < teamclaude-env-output: env.sh's teamclaude block is GENERATED, not filtered
# (xreview PR 11 r1). The endpoints are fixed loopback assignments whatever the input says; from the input
# only three values are read, each kept only when it matches a strict alphabet: the CA path, NO_PROXY and
# API_TIMEOUT_MS. Any other line (a key export, a remote host, userinfo, an account pin) is dropped.
TC_LOOPBACK_PORT=3456
# A CA path is kept only when it names an existing file that starts as a PEM certificate: a key cannot pass as one by
# its shape alone (xreview PR 11 r2).
# r3: the path must also be one of teamclaude's own CA files in the user's config dir (teamclaude-ca.pem, the MITM
# CA; teamclaude-ca-bundle.pem, MITM + TLS-listener CAs), so no part of it is free text from the CLI, the cache or
# remote.env; and the file must parse as an X.509 certificate. r4: without openssl nothing can parse it, so no CA
# line is written (fail closed; claude then trusts only its own roots and a MITM proxy's TLS fails loudly).
_tc_is_ca_file() {
  local cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
  case "$1" in
    "$cfg/teamclaude-ca.pem"|"$cfg/teamclaude-ca-bundle.pem"|"$HOME/.config/teamclaude-ca.pem"|"$HOME/.config/teamclaude-ca-bundle.pem") ;;
    *) return 1 ;;
  esac
  [[ "$1" =~ ^/[A-Za-z0-9._/-]+$ && -f "$1" ]] || return 1
  [[ "$(head -c 27 "$1" 2>/dev/null)" == "-----BEGIN CERTIFICATE-----" ]] || return 1
  command -v openssl >/dev/null 2>&1 || return 1
  openssl x509 -noout -in "$1" >/dev/null 2>&1 || return 1
  return 0
}
# NO_PROXY from policy: the loopback names always, plus each entry that is an IPv4 address or CIDR, an IPv6 literal, a
# dotted DNS name, or a single lowercase label of at most 32 characters, with or without a leading dot (a bare LAN host
# such as `familiar`, or `.local`: PR 11 dropped those, so claude reached familiar:8085 through the proxy). '*' (which
# would bypass the forwarder) and anything else are dropped: a teamclaude client key is tc- + 48 characters, too long
# for a label here, and a key of another shape with `_` or capitals is not a label at all.
# A model id from the cache: claude- and hyphen-separated segments of at most 16 characters each, and an optional
# [1m] (claude-opus-5-5, claude-sonnet-4-5-20250929[1m]). A client key (tc- + 48) never fits a segment (xreview PR 13 r2).
_tc_model_ok() {
  [[ "$1" =~ ^claude(-[a-z0-9.]{1,16}){1,6}(\[1m\])?$ ]]
}
# The teamclaude cache: a private temp file, then rename, so an existing 0644 cache is replaced, never reused. When it
# cannot be replaced, the old cache is removed, or emptied if that fails (xreview PR 13 r2); when permissions allow
# neither, env.sh and stderr say it still holds its old content (r3). env.sh and stderr name what happened.
_tc_cache_write() {
  local f=$1 tmp
  tmp=$(mktemp "${f}.XXXXXX") && printf '%s\n' "$2" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$f" && return 0
  rm -f "${tmp:-}"
  local what
  if rm -f "$f" 2>/dev/null && [[ ! -e "$f" ]]; then
    what="the old cache was removed"
  elif { : > "$f"; } 2>/dev/null; then
    chmod 600 "$f" 2>/dev/null; what="the old cache was emptied"
  else   # say so where it is seen, never claim a cleanup that did not happen (xreview PR 13 r3)
    chmod 600 "$f" 2>/dev/null
    what="it could not be removed or emptied and still holds its old content: remove it by hand"
  fi
  echo "# WARNING: could not rewrite ${f}; ${what}"
  echo "cc: WARNING: could not rewrite ${f}; ${what}" >&2
  return 1
}
_tc_no_proxy() {
  local out="localhost,127.0.0.1,::1" e parts=()
  IFS=',' read -r -a parts <<<"$1"   # read, not an unquoted expansion: a '*' entry must not glob
  for e in "${parts[@]}"; do
    case ",$out," in *",$e,"*) continue ;; esac
    _tc_np_entry "$e" && out="$out,$e"
  done
  printf '%s' "$out"
}
# One NO_PROXY entry: an IPv4 address or CIDR (octets <= 255, no 0.x.x.x, prefix 8..32: never a universal range), a
# host or domain whose every label is at most 32 characters (a client key, tc- + 48, never fits whole, bare or inside
# a dotted name), or an IPv6 literal. Bare single labels start with a letter (LAN hosts: familiar, ubox0).
_tc_np_entry() {
  local e=$1 o p lbl
  if [[ "$e" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})(/([0-9]{1,2}))?$ ]]; then
    for o in 1 2 3 4; do (( 10#${BASH_REMATCH[o]} <= 255 )) || return 1; done
    (( 10#${BASH_REMATCH[1]} != 0 )) || return 1
    p=${BASH_REMATCH[6]}
    [[ -z "$p" ]] || (( 10#$p >= 8 && 10#$p <= 32 )) || return 1
    return 0
  fi
  [[ "$e" =~ ^[0-9a-f]{0,4}(:[0-9a-f]{0,4}){2,7}$ ]] && return 0
  lbl='[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?'
  [[ "$e" =~ ^\.?($lbl\.)+[a-z]{2,32}$ || "$e" =~ ^\.?[a-z]([a-z0-9-]{0,30}[a-z0-9])?$ ]]
}
_tc_env_lines() {
  local mitm="$1" line v ca="" noproxy="" timeout="" model=""
  while IFS= read -r line; do
    case "$line" in
      "export NODE_EXTRA_CA_CERTS="*)
        v=${line#export NODE_EXTRA_CA_CERTS=}; v=${v#\'}; v=${v%\'}
        _tc_is_ca_file "$v" && ca=$v ;;
      "export NO_PROXY="*)
        v=${line#export NO_PROXY=}; v=${v#\'}; v=${v%\'}
        noproxy=$(_tc_no_proxy "$v") ;;
      "export API_TIMEOUT_MS="*)
        v=${line#export API_TIMEOUT_MS=}
        [[ "$v" =~ ^[0-9]{1,9}$ ]] && timeout=$v ;;
      "# TEAMCLAUDE_MODEL="*)   # a hand-set model in the cache survives its rewrite, only as a valid model id
        v=${line#\# TEAMCLAUDE_MODEL=}
        _tc_model_ok "$v" && model=$v ;;
    esac
  done
  local f="${CONFIG_DIR}/teamclaude-remote.env"
  if [[ -f "$f" ]]; then
    local tc_ca
    tc_ca=$(sed -n 's/^TC_CA=//p' "$f" | tail -1 | tr -d "\"'")
    echo "# ${f} is ignored: the local forwarder on 127.0.0.1:${TC_LOOPBACK_PORT} holds the key (no key in env.sh)"
    _tc_is_ca_file "$tc_ca" && ca=$tc_ca
  fi
  # r3: nothing inherited from an earlier backend or the old remote mode survives: no API key (it would also drop
  # Claude Code out of subscription mode), no TC_* remote settings, no ALL_PROXY.
  echo "unset ANTHROPIC_API_KEY TC_KEY TC_REMOTE TC_SCHEME ALL_PROXY all_proxy"
  if [[ -n "$mitm" ]]; then
    local url="http://127.0.0.1:${TC_LOOPBACK_PORT}"
    echo "export HTTPS_PROXY=${url}"
    echo "export HTTP_PROXY=${url}"
    echo "export https_proxy=${url}"
    echo "export http_proxy=${url}"
    noproxy=${noproxy:-$(_tc_no_proxy "")}
    echo "export NO_PROXY='${noproxy}'"
    echo "export no_proxy='${noproxy}'"
    [[ -n "$ca" ]] && echo "export NODE_EXTRA_CA_CERTS='${ca}'"
    echo "unset ANTHROPIC_BASE_URL"
  else
    echo "export ANTHROPIC_BASE_URL=http://localhost:${TC_LOOPBACK_PORT}"
    echo "unset NO_PROXY no_proxy"   # no proxy in this mode, so no bypass list either
  fi
  [[ -n "$timeout" ]] && echo "export API_TIMEOUT_MS=${timeout}"
  [[ -n "$model" ]] && echo "# TEAMCLAUDE_MODEL=${model}"
  return 0
}

_probe_http() {
  curl -s -o /dev/null -w "%{http_code}" --max-time 10 "$@" 2>/dev/null || echo "000"
}

# A probe of the local forwarder: no ~/.curlrc (-q must come first), no proxy from the environment, a literal
# loopback address, and nothing that could carry a key (xreview PR 11 r1).
_probe_loopback() {
  curl -q -s -o /dev/null -w "%{http_code}" --max-time 10 --noproxy '*' "http://127.0.0.1:${TC_LOOPBACK_PORT}$1" 2>/dev/null || echo "000"
}

_status_label() {
  case "$1" in
    200) echo "✓ Ready" ;;
    429) echo "~ Needs quota" ;;
    401|403) echo "✗ Auth failed" ;;
    404) echo "✗ Not enabled" ;;
    000) echo "✗ No response" ;;
    skip:*) echo "- ${1#skip:}" ;;
    *)   echo "? HTTP $1" ;;
  esac
}

_check() {
  # Paid providers (direct, bedrock, vertex, foundry) send a real one-token request that bills; probe them only
  # with --paid. A Bedrock probe loop billed real money in 2026-10 (claude-code-switcher PR 6, fleet rule).
  local paid=0; [[ "${1:-}" == "--paid" ]] && paid=1
  local paid_skip='skip:skipped: paid probe, run `cc check --paid`'
  local skipped_paid=0
  # Collect results into arrays
  local names=() statuses=()

  # teams
  names+=("teams"); statuses+=("skip:OAuth (use 'claude')")

  # teamclaude — probe the control endpoint (works for both reverse-proxy and MITM)
  local code
  # the local forwarder answers for the remote proxy; no key is sent from here (row d3d3cc19)
  code=$(_probe_loopback /teamclaude/status)
  names+=("teamclaude"); statuses+=("$code")

  # direct
  if [[ -n "${ANTHROPIC_API_KEY:-}" && $paid == 0 ]]; then
    names+=("direct"); statuses+=("$paid_skip"); skipped_paid=1
  elif [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
    local code
    code=$(_probe_http https://api.anthropic.com/v1/messages \
      -H "x-api-key: ${ANTHROPIC_API_KEY}" \
      -H "anthropic-version: 2023-06-01" \
      -H "content-type: application/json" \
      -d '{"model":"'"$(_opus_model direct)"'","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}')
    names+=("direct"); statuses+=("$code")
  else
    names+=("direct"); statuses+=("skip:No API key")
  fi

  # bedrock
  if command -v aws &>/dev/null && [[ $paid == 0 ]]; then
    names+=("bedrock"); statuses+=("$paid_skip"); skipped_paid=1
  elif command -v aws &>/dev/null; then
    local body tmpfile="/tmp/cc-check-bedrock.json"
    body=$(echo '{"anthropic_version":"bedrock-2023-05-31","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}' | base64 -w0)
    if aws bedrock-runtime invoke-model --region us-west-1 \
      --model-id "$(_opus_model bedrock)" \
      --content-type "application/json" --accept "application/json" \
      --body "$body" "$tmpfile" >/dev/null 2>&1; then
      names+=("bedrock"); statuses+=("200")
    else
      names+=("bedrock"); statuses+=("000")
    fi
    rm -f "$tmpfile"
  else
    names+=("bedrock"); statuses+=("skip:No aws CLI")
  fi

  # vertex — probe multiple models
  local vtx_token vtx_project
  vtx_token=$("$GCLOUD" auth print-access-token 2>/dev/null || echo "")
  vtx_project=$("$GCLOUD" config get-value project 2>/dev/null || echo "")
  if [[ -n "$vtx_token" && -n "$vtx_project" && $paid == 0 ]]; then
    names+=("vertex"); statuses+=("$paid_skip"); skipped_paid=1
  elif [[ -n "$vtx_token" && -n "$vtx_project" ]]; then
    local vtx_region="us-east5"
    local vtx_model code
    for vtx_model in "$(_opus_model vertex)" "$(_sonnet_model vertex)" "$(_haiku_model vertex)"; do
      code=$(_probe_http \
        "https://${vtx_region}-aiplatform.googleapis.com/v1/projects/${vtx_project}/locations/${vtx_region}/publishers/anthropic/models/${vtx_model}:streamRawPredict" \
        -H "Authorization: Bearer ${vtx_token}" \
        -H "Content-Type: application/json" \
        -d '{"anthropic_version":"vertex-2023-10-16","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}')
      names+=("vertex:${vtx_model%%@*}"); statuses+=("$code")
    done
  else
    names+=("vertex"); statuses+=("skip:No gcloud auth")
  fi

  # foundry
  local fnd_endpoint="${AZURE_FOUNDRY_ENDPOINT:-${ANTHROPIC_BASE_URL:-}}"
  local fnd_key="${AZURE_ANTHROPIC_API_KEY:-${ANTHROPIC_API_KEY:-}}"
  if [[ -n "$fnd_endpoint" && -n "$fnd_key" && $paid == 0 ]]; then
    names+=("foundry"); statuses+=("$paid_skip"); skipped_paid=1
  elif [[ -n "$fnd_endpoint" && -n "$fnd_key" ]]; then
    local code
    code=$(_probe_http "${fnd_endpoint}" \
      -H "api-key: ${fnd_key}" \
      -H "content-type: application/json" \
      -d '{"model":"'"$(_opus_model foundry)"'","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}')
    names+=("foundry"); statuses+=("$code")
  else
    names+=("foundry"); statuses+=("skip:No endpoint/key")
  fi

  # ollama
  local ollama_url; ollama_url=$(_ollama_url)
  local code
  code=$(_probe_http "${ollama_url}/v1/messages" \
    -H "x-api-key: ollama" \
    -H "anthropic-version: 2023-06-01" \
    -H "content-type: application/json" \
    -d '{"model":"'"$(_ollama_default_model)"'","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}')
  names+=("ollama"); statuses+=("$code")

  # Render table
  local nw=28 sw=46
  echo ""
  printf "  ┌─%-${nw}s─┬─%-${sw}s─┐\n" "$(printf '%0.s─' $(seq 1 $nw))" "$(printf '%0.s─' $(seq 1 $sw))"
  printf "  │ %-${nw}s │ %-${sw}s │\n" "Provider" "Status"
  printf "  ├─%-${nw}s─┼─%-${sw}s─┤\n" "$(printf '%0.s─' $(seq 1 $nw))" "$(printf '%0.s─' $(seq 1 $sw))"
  local i
  for i in "${!names[@]}"; do
    local label
    label=$(_status_label "${statuses[$i]}")
    printf "  │ %-${nw}s │ %-${sw}s │\n" "${names[$i]}" "$label"
  done
  printf "  └─%-${nw}s─┴─%-${sw}s─┘\n" "$(printf '%0.s─' $(seq 1 $nw))" "$(printf '%0.s─' $(seq 1 $sw))"
  [[ $skipped_paid == 1 ]] && echo "  cc check --paid also probes direct/bedrock/vertex/foundry — paid probes bill real money"
  echo ""
}

# ── Setup commands ────────────────────────────────────────────────────────────
_setup_bedrock() {
  echo ""
  echo "  AWS Bedrock Setup"
  echo "  ─────────────────"

  # Check if aws CLI exists
  if ! command -v aws &>/dev/null; then
    echo "  ✗ AWS CLI not found. Install: https://aws.amazon.com/cli/"
    return 1
  fi

  # Check existing credentials
  if [[ -f ~/.aws/credentials ]] && grep -q aws_access_key_id ~/.aws/credentials 2>/dev/null; then
    echo "  Found existing ~/.aws/credentials"
    read -p "  Overwrite? [y/N] " -n 1 -r
    echo
    [[ ! $REPLY =~ ^[Yy]$ ]] && echo "  Aborted." && return 0
  fi

  read -p "  AWS Access Key ID: " aws_key
  read -s -p "  AWS Secret Access Key: " aws_secret
  echo
  read -p "  Region [us-west-1]: " aws_region
  aws_region="${aws_region:-us-west-1}"

  mkdir -p ~/.aws || { echo "  ✗ cannot make ~/.aws"; return 1; }
  cat > ~/.aws/credentials <<EOF || { echo "  ✗ cannot write ~/.aws/credentials"; return 1; }
[default]
aws_access_key_id = ${aws_key}
aws_secret_access_key = ${aws_secret}
EOF
  chmod 600 ~/.aws/credentials || { echo "  ✗ cannot make ~/.aws/credentials owner-only"; return 1; }

  cat > ~/.aws/config <<EOF || { echo "  ✗ cannot write ~/.aws/config"; return 1; }
[default]
region = ${aws_region}
output = json
EOF

  echo ""
  echo "  ✓ AWS credentials saved to ~/.aws/credentials"
  echo "  ✓ Region set to ${aws_region}"
  echo ""
  echo "  Run 'cc bedrock' to switch to Bedrock provider"
  echo ""
  return 0
}

_setup_vertex() {
  echo ""
  echo "  Google Vertex AI Setup"
  echo "  ──────────────────────"

  if [[ ! -x "$GCLOUD" ]]; then
    echo "  ✗ gcloud not found at ${GCLOUD}"
    echo "  Install: https://cloud.google.com/sdk/docs/install"
    return 1
  fi

  echo "  Opening browser for Google Cloud authentication..."
  "$GCLOUD" auth login || { echo "  ✗ gcloud auth login failed"; return 1; }

  echo ""
  read -p "  GCP Project ID: " gcp_project
  [[ -n "$gcp_project" ]] || { echo "  ✗ no project ID given; nothing set"; return 1; }
  "$GCLOUD" config set project "$gcp_project" || { echo "  ✗ gcloud config set project ${gcp_project} failed"; return 1; }

  echo ""
  echo "  ✓ Authenticated with Google Cloud"
  echo "  ✓ Project set to ${gcp_project}"
  echo ""
  echo "  Run 'cc vertex' to switch to Vertex AI provider"
  echo ""
  return 0
}

_setup_foundry() {
  echo ""
  echo "  Azure AI Foundry Setup"
  echo "  ──────────────────────"

  echo ""
  echo "  Option A: Resource name (e.g. 'my-resource')"
  echo "  Option B: Full URL (e.g. https://my-resource.services.ai.azure.com/...)"
  echo ""
  read -p "  Azure resource name or URL: " azure_input
  [[ -n "$azure_input" ]] || { echo "  ✗ no resource name or URL given; ${CONFIG_DIR}/foundry.env unchanged"; return 1; }

  # Detect if it's a URL or a resource name
  local resource="" base_url=""
  if [[ "$azure_input" == https://* ]]; then
    base_url="$azure_input"
  else
    resource="$azure_input"
  fi

  read -s -p "  Azure API Key (or Enter for Azure AD auth): " azure_key
  echo

  local foundry_env="${CONFIG_DIR}/foundry.env"
  # the group ends on true: an empty key (Azure AD auth) is a success; only the redirection failing fails it
  {
    echo "# Azure AI Foundry credentials (sourced by cc foundry)"
    [[ -n "$resource" ]] && echo "export ANTHROPIC_FOUNDRY_RESOURCE=\"${resource}\""
    [[ -n "$base_url" ]] && echo "export ANTHROPIC_FOUNDRY_BASE_URL=\"${base_url}\""
    [[ -n "$azure_key" ]] && echo "export ANTHROPIC_FOUNDRY_API_KEY=\"${azure_key}\""
    true
  } > "$foundry_env" || { echo "  ✗ cannot write ${foundry_env}"; return 1; }
  chmod 600 "$foundry_env" || { echo "  ✗ cannot make ${foundry_env} owner-only"; return 1; }

  echo ""
  echo "  ✓ Azure credentials saved to ${foundry_env}"
  echo ""
  echo "  Run 'cc foundry' to switch to Azure AI Foundry"
  echo ""
  return 0
}

_setup_direct() {
  echo ""
  echo "  Direct Anthropic API Setup"
  echo "  ──────────────────────────"

  read -s -p "  Anthropic API Key: " api_key
  echo

  local direct_env="${CONFIG_DIR}/direct.env"
  [[ -n "$api_key" ]] || { echo "  ✗ no key given; ${direct_env} unchanged"; return 1; }
  cat > "$direct_env" <<EOF || { echo "  ✗ cannot write ${direct_env}"; return 1; }
# Direct Anthropic API key (sourced by cc direct)
export ANTHROPIC_API_KEY="${api_key}"
EOF
  chmod 600 "$direct_env" || { echo "  ✗ cannot make ${direct_env} owner-only"; return 1; }

  echo ""
  echo "  ✓ API key saved to ${direct_env}"
  echo ""
  echo "  Run 'cc direct' to switch to direct API"
  echo ""
  return 0
}

_setup_teams() {
  echo ""
  echo "  Claude Teams Setup"
  echo "  ──────────────────"
  echo ""
  echo "  Teams uses OAuth browser login - no credentials needed!"
  echo ""
  echo "  Requirements:"
  echo "    • Claude Teams or Claude Pro subscription"
  echo "    • Browser access for OAuth flow"
  echo ""
  echo "  Run 'cc teams' to switch, then start Claude Code."
  echo "  A browser window will open for authentication."
  echo ""
  return 0
}

_setup_ollama() {
  echo ""
  echo "  Ollama Setup (requires Ollama v0.14+)"
  echo "  ──────────────────────────────────────"
  echo ""

  # Check if ollama is installed
  if ! command -v ollama &>/dev/null; then
    echo "  ✗ Ollama not found. Install: https://ollama.com/download"
    return 1
  fi

  local version
  version=$(ollama --version 2>/dev/null | grep -oP '[\d.]+' | head -1)
  echo "  Found Ollama ${version:-unknown}"

  read -p "  Ollama URL [http://localhost:11434]: " ollama_url
  ollama_url="${ollama_url:-http://localhost:11434}"

  # List available models if Ollama is running
  echo ""
  if curl -s "${ollama_url}/api/tags" >/dev/null 2>&1; then
    echo "  Available models:"
    curl -s "${ollama_url}/api/tags" | python3 -c "
import json, sys
d = json.load(sys.stdin)
for m in d.get('models', []):
    size = m.get('size', 0) / 1e9
    print(f'    {m[\"name\"]:35s} {size:.1f} GB')
" 2>/dev/null || echo "    (could not list models)"
    echo ""
  else
    echo "  ⚠ Ollama not reachable at ${ollama_url} — start it with: ollama serve"
    echo ""
  fi

  read -p "  Default model [qwen3-coder]: " ollama_model
  ollama_model="${ollama_model:-qwen3-coder}"

  echo ""
  echo "  Tier mapping (optional — maps cc opus/sonnet/haiku to Ollama models)"
  echo "  Press Enter to use default model for all tiers."
  read -p "  Opus model [${ollama_model}]: " opus_model
  opus_model="${opus_model:-${ollama_model}}"
  read -p "  Sonnet model [${ollama_model}]: " sonnet_model
  sonnet_model="${sonnet_model:-${ollama_model}}"
  read -p "  Haiku model [${ollama_model}]: " haiku_model
  haiku_model="${haiku_model:-${ollama_model}}"

  local ollama_env="${CONFIG_DIR}/ollama.env"
  cat > "$ollama_env" <<EOF || { echo "  ✗ cannot write ${ollama_env}"; return 1; }
# Ollama configuration (sourced by cc ollama)
export OLLAMA_URL="${ollama_url}"
export OLLAMA_MODEL="${ollama_model}"
export OLLAMA_OPUS_MODEL="${opus_model}"
export OLLAMA_SONNET_MODEL="${sonnet_model}"
export OLLAMA_HAIKU_MODEL="${haiku_model}"
EOF
  chmod 600 "$ollama_env" || { echo "  ✗ cannot make ${ollama_env} owner-only"; return 1; }

  echo ""
  echo "  ✓ Ollama config saved to ${ollama_env}"
  echo ""
  echo "  Run 'cc ollama' to switch to Ollama"
  echo "  Run 'cc ollama MODEL' to switch and override the model"
  echo ""
  return 0
}

# ── Commands ─────────────────────────────────────────────────────────────────
_status() {
  local provider; provider=$(_active)
  local model;    model=$(_current_model)
  echo ""
  echo "  ╔══ Claude Code Backend ══════════════════╗"
  case "$provider" in
    teams)   echo "  ║  Provider : Claude Teams (OAuth)        ║" ;;
    teamclaude) echo "  ║  Provider : teamclaude (proxy :3456)    ║" ;;
    direct)  echo "  ║  Provider : Direct Anthropic API        ║" ;;
    bedrock) echo "  ║  Provider : Amazon Bedrock (us-west-1)  ║" ;;
    vertex)  echo "  ║  Provider : Google Vertex AI            ║" ;;
    foundry) echo "  ║  Provider : Azure AI Foundry            ║" ;;
    ollama)  echo "  ║  Provider : Ollama (local)               ║" ;;
  esac
  echo "  ║  Model    : ${model}"
  case "$model" in
    *opus-4-5*)   echo "  ║  ⚡ Opus 4.5 (legacy) — run: cc opus" ;;
    *sonnet-4-5*) echo "  ║  ⚡ Sonnet 4.5 (legacy, retires 2026-11-30) — run: cc opus" ;;
    *sonnet*)     echo "  ║  ⚡ Sonnet fallback — run: cc opus" ;;
    *haiku*)      echo "  ║  ⚡ Haiku fallback — run: cc opus" ;;
  esac
  echo "  ╚═════════════════════════════════════════╝"
  echo ""
  echo "  Providers : cc teams | teamclaude [--mitm] | direct | bedrock | vertex | foundry | ollama"
  echo "  Models    : cc opus | opus45 | sonnet | sonnet45 | haiku"
  echo "  Diagnose  : cc check"
  echo ""
}

_status_full() {
  _status
  _check "${@}"
}

# ── --json / --dry-run helpers ────────────────────────────────────────────────
# Values reach Python as data (environment), never spliced into its source (xreview PR 11 r2).
_status_json() {
  CC_J_PROVIDER="$(_active)" CC_J_MODEL="$(_current_model)" CC_J_VERSION="$CC_VERSION" CC_J_ENV="$ENV_FILE" \
  CC_J_CFG="$CONFIG_DIR" python3 -c '
import json, os
e = os.environ
print(json.dumps({"provider": e["CC_J_PROVIDER"], "model": e["CC_J_MODEL"], "version": e["CC_J_VERSION"],
                  "env_file": e["CC_J_ENV"], "config_dir": e["CC_J_CFG"]}))
'
}

_result_json() {
  CC_J_CMD="$CMD" CC_J_PROVIDER="$(_active)" CC_J_MODEL="$(_current_model)" python3 -c '
import json, os
e = os.environ
print(json.dumps({"ok": True, "dry_run": False, "command": e["CC_J_CMD"], "provider": e["CC_J_PROVIDER"],
                  "model": e["CC_J_MODEL"]}))
'
}

# The dry-run sandbox lives inside the config dir (mode 0700), so the copies it holds (env.sh can carry an API key)
# get the same protection as the originals and never land in /tmp. Its root holds only owner (this run's pid, boot id and pid namespace), cfg/
# and the settings copy; config entries go into cfg/ only, so none can collide with the settings copy (xreview #15 r1
# #1). In cfg/, the files cc writes are copied in and everything else is a symlink, read-only for cc. With no config
# dir there is nothing to protect and the real dir is not made: the sandbox goes to the runtime dir. It is removed on
# any exit; one a SIGKILLed run left is swept by the next dry run (_dry_sweep).
# _cc_could_mkdir DIR: would `mkdir -p DIR` succeed? Decided without writing: the nearest path that exists, walking up,
# must be a directory this user can write and enter (a regular file or dangling link in the way fails it), and every
# missing component must fit the filesystem's NAME_MAX and the whole path its PATH_MAX, counted in bytes (xreview #15
# r11 #1). A limit that cannot be read counts as a failure: in doubt, the plan says the switch would fail.
_cc_could_mkdir() {
  local p="$1" missing=() c name_max path_max
  while [[ ! -e "$p" && ! -L "$p" ]]; do missing+=("$(basename -- "$p")"); p=$(dirname -- "$p"); done
  [[ -d "$p" && -w "$p" && -x "$p" ]] || return 1
  name_max=$(getconf NAME_MAX "$p" 2>/dev/null); path_max=$(getconf PATH_MAX "$p" 2>/dev/null)
  [[ "$name_max" =~ ^[0-9]+$ && "$path_max" =~ ^[0-9]+$ ]] || return 1
  for c in "${missing[@]}"; do (( $(printf '%s' "$c" | wc -c) <= name_max )) || return 1; done
  (( $(printf '%s' "$1" | wc -c) < path_max ))
}
_dry_setup() {
  _cc_real_cfg=$CONFIG_DIR; _cc_real_settings=$SETTINGS
  if [[ -d "$CONFIG_DIR" ]]; then
    _dry_sweep
    _cc_sbx=$(mktemp -d "$CONFIG_DIR/.dry-run.XXXXXX") || { echo "cc: cannot make a dry-run sandbox in $CONFIG_DIR" >&2; exit 1; }
  elif ! _cc_could_mkdir "$CONFIG_DIR"; then
    # the real switch would stop at its mkdir, so the plan must not say it would work (xreview #15 r10 #2)
    echo "cc --dry-run: this switch would fail: cannot make ${CONFIG_DIR}; nothing was written" >&2; exit 1
  else
    _cc_sbx=$(mktemp -d "${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}/cc-dry-run.XXXXXX") || { echo "cc: cannot make a dry-run sandbox" >&2; exit 1; }
  fi
  trap 'rm -rf -- "$_cc_sbx"' EXIT
  trap 'exit 130' INT TERM
  chmod 700 "$_cc_sbx" && printf 'cc-owner-1 %s %s %s\n' "$$" "$(_cc_boot)" "$(_cc_pidns)" > "$_cc_sbx/owner" \
    && mkdir "$_cc_sbx/cfg" || exit 1
  local f n
  if [[ -d "$CONFIG_DIR" ]]; then
    for f in "$CONFIG_DIR"/* "$CONFIG_DIR"/.[!.]*; do
      [[ -e "$f" || -L "$f" ]] || continue
      n=${f##*/}
      case "$n" in .dry-run.*) continue ;; esac
      case "$n" in
        model)
          # the model file is replaced by a rename, so its own mode does not matter; what does is what lies at its
          # path: a link is replaced (kept as a link here), a directory fails the rename (made here too)
          if [[ -L "$f" ]]; then ln -s -- "$f" "$_cc_sbx/cfg/$n" || exit 1
          elif [[ -d "$f" ]]; then mkdir -- "$_cc_sbx/cfg/$n" || exit 1
          elif [[ -r "$f" ]]; then cp -p -- "$f" "$_cc_sbx/cfg/$n" || exit 1
          # one this user cannot read is still replaced by the rename (xreview PR 17 r1 #3): an empty stand-in, which
          # the report reads as "unchanged" (a real write is never empty)
          else : > "$_cc_sbx/cfg/$n" || exit 1; fi ;;
        active-backend|env.sh|teamclaude.env|ollama.env)
          cp -p -- "$f" "$_cc_sbx/cfg/$n" || exit 1
          # env.sh is always chmodded after its write, which only its owner can do (xreview #15 r15 #1)
          [[ -w "$f" && ( "$n" != env.sh || -O "$f" ) ]] || chmod a-w -- "$_cc_sbx/cfg/$n" || exit 1 ;;
        *) ln -s -- "$f" "$_cc_sbx/cfg/$n" || exit 1 ;;
      esac
    done
  fi
  # A copy is ours, whoever owns the original (cp -p keeps no owner for an unprivileged caller): what this user cannot
  # write for real, the sandbox does not let it write either, so the plan fails where the switch would (xreview #15
  # r14: a root-owned 0644 settings.json). A config dir it cannot add files to already stops the dry run at its mktemp.
  if [[ -f "$SETTINGS" ]]; then
    cp -p -- "$SETTINGS" "$_cc_sbx/settings.json" || exit 1
    [[ -w "$SETTINGS" ]] || chmod a-w -- "$_cc_sbx/settings.json" || exit 1
    SETTINGS="$_cc_sbx/settings.json"
  else SETTINGS="$_cc_sbx/settings.absent"; fi
  CONFIG_DIR="$_cc_sbx/cfg"; ACTIVE_FILE="$CONFIG_DIR/active-backend"; ENV_FILE="$CONFIG_DIR/env.sh"
  MODEL_FILE="$CONFIG_DIR/model"
}

# A sandbox is swept only when it is provably one of cc's and its run is gone (xreview #15 r1 #4): the exact mktemp
# name shape, a real directory (no link) owned by this user, an owner file (no link, ours) naming a pid for which the
# kernel answers "no such process". A pid that runs (even a reused one) or that cannot be signalled (another user's:
# EPERM, xreview #15 r2 #4) keeps it, as does any other doubt; no age is trusted. The owner line is "cc-owner-1 pid boot pidns"; only that exact tagged shape is ever probed (xreview #15 r8 #1: an untagged
# three-field line could be read as either layout):
# a pid means something only in the boot of the kernel and the pid namespace that wrote it. A hostname proves neither
# (two machines can share one over NFS, and the initial pid namespace has the same inode everywhere: xreview #15 r6 #1,
# r7 #1), so the kernel's boot_id stands for the machine. A sandbox from another machine, boot or container sharing this
# config dir is never probed, only kept, as is one whose identity is unknown; one a SIGKILLed run left before a reboot
# therefore stays until removed by hand (it is inside the 0700 config dir).
_cc_pidns() { local n; n=$(readlink /proc/self/ns/pid 2>/dev/null); [[ "$n" =~ ^pid:\[[0-9]+\]$ ]] && echo "$n" || echo "?"; }
_cc_boot() {
  local b; b=$(head -c 64 /proc/sys/kernel/random/boot_id 2>/dev/null); b=${b%$'\n'}
  [[ "$b" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] && echo "$b" || echo "?"
}
_dry_sweep() {
  local d tag pid boot ns rest err me_ns me_boot
  me_ns=$(_cc_pidns); me_boot=$(_cc_boot)
  [[ "$me_boot" != "?" && "$me_ns" != "?" ]] || return 0   # this run's own identity unknown: sweep nothing
  for d in "$CONFIG_DIR"/.dry-run.??????; do
    [[ -d "$d" && ! -L "$d" && -O "$d" && -f "$d/owner" && ! -L "$d/owner" && -O "$d/owner" ]] || continue
    tag=""; pid=""; boot=""; ns=""; rest=""
    read -r tag pid boot ns rest < <(head -c 256 -- "$d/owner" 2>/dev/null) || :
    [[ "$tag" == cc-owner-1 && "$pid" =~ ^[1-9][0-9]{0,9}$ && -z "$rest" ]] || continue
    [[ "$boot" == "$me_boot" && "$ns" == "$me_ns" ]] || continue
    err=$(LC_ALL=C kill -0 "$pid" 2>&1)   # empty when it runs; EPERM's text when it is another user's
    [[ "$err" == *"No such process"* ]] || continue
    rm -rf -- "$d"
  done
}

# What the sandboxed run changed, against the real files: backend, model, env.sh by variable NAME (values are never
# printed: env.sh can carry an API key), and the files that would change.
_dry_report() {
  CC_REAL="$_cc_real_cfg" CC_SBX="$CONFIG_DIR" CC_REAL_SETTINGS="$_cc_real_settings" CC_SBX_SETTINGS="$SETTINGS" \
  CC_J_CMD="$CMD" CC_J_JSON="$CC_JSON" python3 -c '
import json, os, re
e = os.environ
R, S = e["CC_REAL"], e["CC_SBX"]
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*$")
MID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:@/-]*(\[1m\])?$")
def read(p):
    try:
        with open(p, encoding="utf-8", errors="replace") as f: return f.read()
    except OSError: return None
def model_file(d):
    t = read(os.path.join(d, "model"))
    m = t.split("\n", 1)[0] if t else ""
    return m if m and len(m) <= 128 and MID.match(m) else None
def envmap(text, d):
    exp, uns = {}, set()
    for line in (text or "").splitlines():
        line = line.strip()
        if line == "# cc-model-file-1":
            # the reader exports the model file as ANTHROPIC_MODEL when sourced (xreview PR 17 r1 #4)
            m = model_file(d)
            if m: exp["ANTHROPIC_MODEL"] = m; uns.discard("ANTHROPIC_MODEL")
            else: uns.add("ANTHROPIC_MODEL"); exp.pop("ANTHROPIC_MODEL", None)
            continue
        m = re.match(r"export\s+([A-Za-z_][A-Za-z0-9_]*)=(.*)$", line)
        if m:
            exp[m.group(1)] = m.group(2); uns.discard(m.group(1)); continue
        m = re.match(r"unset\s+(.*)$", line)
        if m:
            for n in m.group(1).split("#")[0].split():
                if NAME.match(n): uns.add(n); exp.pop(n, None)
    return exp, uns
def model(d, p):
    # the model file first, as _current_model reads it; settings.json for a host that has none yet
    m = model_file(d)
    if m: return m
    try:
        with open(p) as f: return str(json.load(f).get("model", "unknown"))
    except Exception: return "unknown"
def settings(p):
    try:
        with open(p) as f: return json.load(f)
    except Exception: return None
def active(d):
    t = read(os.path.join(d, "active-backend"))
    return t.strip() if t else "direct"
def body(t, name):
    if t is None or name != "env.sh": return t
    return "\n".join(l for l in t.splitlines() if not l.startswith("# Claude Code active backend:"))
bexp, _ = envmap(read(os.path.join(R, "env.sh")), R)
aexp, auns = envmap(read(os.path.join(S, "env.sh")), S)
env = {"set": sorted(aexp), "unset": sorted(auns - set(aexp)),
       "changed": sorted(n for n in aexp if bexp.get(n) != aexp[n]),
       "dropped": sorted(n for n in bexp if n not in aexp)}
files = []
for n in sorted(os.listdir(S)):
    p = os.path.join(S, n)
    if os.path.islink(p) or not os.path.isfile(p): continue
    if n == "model" and read(p) == "": continue   # the stand-in for an unreadable model file, never written
    if body(read(p), n) != body(read(os.path.join(R, n)), n): files.append(n)
if settings(e["CC_SBX_SETTINGS"]) != settings(e["CC_REAL_SETTINGS"]): files.append("settings.json")
plan = {"dry_run": True, "command": e["CC_J_CMD"],
        "backend": {"from": active(R), "to": active(S)},
        "model": {"from": model(R, e["CC_REAL_SETTINGS"]), "to": model(S, e["CC_SBX_SETTINGS"])},
        "env": env, "files": files}
if e["CC_J_JSON"] == "1":
    print(json.dumps(plan)); raise SystemExit
def ft(d): return d["from"] if d["from"] == d["to"] else d["from"] + " \u2192 " + d["to"]
def same(d): return " (unchanged)" if d["from"] == d["to"] else ""
print("")
print("  cc --dry-run " + e["CC_J_CMD"] + ": nothing written")
print("    backend : " + ft(plan["backend"]) + same(plan["backend"]))
print("    model   : " + ft(plan["model"]) + same(plan["model"]))
parts = [w + " " + " ".join(env[k]) for w, k in (("sets", "changed"), ("drops", "dropped")) if env[k]]
print("    env.sh  : " + ("; ".join(parts) if parts else "no variable changes") + " (names only)")
print("    files   : " + (" ".join(files) if files else "none"))
print("")
'
}

# ── Main ──────────────────────────────────────────────────────────────────────
exec 3>&1
if [[ $CC_DRY -eq 1 ]]; then
  _dry_setup
  exec 1>/dev/null        # the command's own text ("Switched to ...") would describe a write that is not happening
elif [[ $CC_JSON -eq 1 && $_cc_writes == 1 ]]; then
  exec 1>&2               # the human text goes to stderr; stdout carries only the JSON
fi

case "$CMD" in
  teams|direct|bedrock|vertex|foundry)
    provider="$CMD"
    model=$(_opus_model "$provider")
    echo "$provider" > "$ACTIVE_FILE" || _cc_failed=1
    _write_env "$provider"
    _set_model "$model"
    echo ""
    echo "  → Switched to ${provider}"
    # If called via shell function wrapper (bashrc cc()), env is auto-sourced.
    # If called directly, remind user to source.
    if [[ "${CC_AUTO_SOURCE:-}" != "1" ]]; then
      echo "    Run: source ~/.config/claude-code/env.sh   (or open a new terminal)"
    fi
    echo ""
    ;;

  teamclaude)
    # cc teamclaude        → normal reverse-proxy mode
    # cc teamclaude --mitm → MITM forward-proxy mode
    if [[ "${2:-}" == "--mitm" ]]; then
      provider="teamclaude-mitm"
      mode_label="MITM proxy"
    else
      provider="teamclaude"
      mode_label="reverse proxy"
    fi
    echo "teamclaude" > "$ACTIVE_FILE" || _cc_failed=1
    _write_env "$provider"
    tc_model=$(sed -n "s/^#\s*TEAMCLAUDE_MODEL=//p" "${CONFIG_DIR}/teamclaude.env" 2>/dev/null | tail -1)
    # a model id, nothing else: the cache is text a key could sit in (xreview PR 11 r2)
    _tc_model_ok "$tc_model" && _set_model "$tc_model"
    echo ""
    echo "  → Switched to teamclaude (${mode_label} :3456)"
    if [[ "${CC_AUTO_SOURCE:-}" != "1" ]]; then
      echo "    Run: source ~/.config/claude-code/env.sh   (or open a new terminal)"
    fi
    echo ""
    ;;

  ollama)
    provider="ollama"
    # Optional model override: cc ollama deepseek-r1:70b
    if [[ -n "${2:-}" ]]; then
      # A model name only (xreview #15 r1 #2): it is spliced into the sed program and the heredoc below, so a | or a
      # newline in it could add a sed command such as `w /some/file`. This alphabet has none of sed's or the shell's
      # special characters (| & \ " $ ` newline).
      _ollama_re='^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$'
      if [[ ! "$2" =~ $_ollama_re ]]; then
        echo "  ✗ not an Ollama model name (letters, digits and . _ : / -, at most 128)" >&2; exit 2
      fi
      ollama_env=$(_ollama_env)
      if [[ -f "$ollama_env" ]]; then
        # replace the line, or add it when the file has none (xreview #15 r3 #4: a URL-only file kept the default)
        _og=0; grep -q '^export *OLLAMA_MODEL=' "$ollama_env" || _og=$?
        if [[ $_og -eq 0 ]]; then
          sed -i "s|^export *OLLAMA_MODEL=.*|export OLLAMA_MODEL=\"${2}\"|" "$ollama_env" || _cc_failed=1
        elif [[ $_og -eq 1 ]]; then
          # a file whose last line has no newline gets one first, or the line would join it (xreview #15 r4 #2)
          _onl=""; [[ -s "$ollama_env" && -n "$(tail -c1 "$ollama_env")" ]] && _onl=$'\n'
          printf '%sexport OLLAMA_MODEL="%s"\n' "$_onl" "$2" >> "$ollama_env" || _cc_failed=1
        else
          echo "  ✗ cannot read ${ollama_env}" >&2; _cc_failed=1
        fi
      else
        mkdir -p "$CONFIG_DIR"
        cat > "$ollama_env" <<EOF || _cc_failed=1
export OLLAMA_URL="http://localhost:11434"
export OLLAMA_MODEL="${2}"
export OLLAMA_OPUS_MODEL="${2}"
export OLLAMA_SONNET_MODEL="${2}"
export OLLAMA_HAIKU_MODEL="${2}"
EOF
        chmod 600 "$ollama_env" || _cc_failed=1
      fi
    fi
    ollama_model=$(_ollama_default_model)
    echo "$provider" > "$ACTIVE_FILE" || _cc_failed=1
    _write_env "$provider"
    _set_model "$ollama_model"
    echo ""
    echo "  → Switched to Ollama (model: ${ollama_model})"
    echo "    URL: $(_url_shown "$(_ollama_url)")"
    if [[ "${CC_AUTO_SOURCE:-}" != "1" ]]; then
      echo "    Run: source ~/.config/claude-code/env.sh   (or open a new terminal)"
    fi
    echo ""
    ;;

  opus)
    provider=$(_active)
    model=$(_opus_model "$provider")
    _set_model "$model"
    echo "  → Opus 5.5 on $(_active)"
    ;;

  opus45)
    provider=$(_active)
    model=$(_opus45_model "$provider")
    _set_model "$model"
    echo "  → Opus 4.5 (legacy) on ${provider}  (open new Claude Code session to take effect)"
    ;;

  sonnet)
    provider=$(_active)
    model=$(_sonnet_model "$provider")
    _set_model "$model"
    echo "  → Sonnet 5.5 on ${provider}  (open new Claude Code session to take effect)"
    ;;

  sonnet45)
    provider=$(_active)
    model=$(_sonnet45_model "$provider")
    _set_model "$model"
    echo "  → Sonnet 4.5 (legacy, retires 2026-11-30) on ${provider}  (open new Claude Code session to take effect)"
    ;;

  haiku)
    provider=$(_active)
    model=$(_haiku_model "$provider")
    _set_model "$model"
    echo "  → Haiku 5.5 on ${provider}  (open new Claude Code session to take effect)"
    ;;

  check)
    _check "${2:-}"
    ;;

  setup-bedrock)
    _setup_bedrock || _cc_failed=1
    ;;

  setup-vertex)
    _setup_vertex || _cc_failed=1
    ;;

  setup-foundry)
    _setup_foundry || _cc_failed=1
    ;;

  setup-direct)
    _setup_direct || _cc_failed=1
    ;;

  setup-teams)
    _setup_teams || _cc_failed=1
    ;;
  setup-teamclaude)
    echo ""
    echo "  teamclaude Setup"
    echo "  ──────────────────"
    echo ""
    echo "  The teamclaude proxy allows multi-account Teams management."
    echo ""
    echo "  Requirements:"
    echo "    • Local teamclaude proxy running on :3456"
    echo "    • teamclaude CLI installed (npm link from ~/Projects/teamclaude)"
    echo ""
    echo "  Modes:"
    echo "    cc teamclaude          Reverse proxy (ANTHROPIC_BASE_URL)"
    echo "    cc teamclaude --mitm   MITM forward proxy (HTTPS_PROXY + CA cert)"
    echo ""
    if command -v teamclaude &>/dev/null; then
      echo "  ✓ teamclaude CLI found"
      echo "  Switch with: cc teamclaude  or  cc teamclaude --mitm"
    else
      echo "  ✗ teamclaude CLI not found. Install with:"
      echo "    cd ~/Projects/teamclaude && npm link"
      _cc_failed=1
    fi
    echo ""
    ;;

  setup-ollama)
    _setup_ollama || _cc_failed=1
    ;;

  setup)
    echo ""
    echo "  cc setup-teams      Info on Claude Teams OAuth login"
    echo "  cc setup-direct     Configure Anthropic API key"
    echo "  cc setup-bedrock    Configure AWS credentials for Bedrock"
    echo "  cc setup-vertex     Authenticate with Google Cloud"
    echo "  cc setup-foundry    Configure Azure AI Foundry endpoint"
    echo "  cc setup-teamclaude   Configure teamclaude proxy"
    echo "  cc setup-ollama     Configure local Ollama instance"
    echo "  cc setup-accounts   Set up multiple Teams accounts"
    echo ""
    ;;

  status|"")
    # a JSON form that could not be produced is a failure, never an empty exit 0 (xreview #15 r3 #3)
    if [[ $CC_JSON -eq 1 ]]; then _status_json || _cc_failed=1; else _status; fi
    ;;

  help|-h|--help)
    echo ""
    echo "  cc — Claude Code backend switcher"
    echo ""
    echo "  SETUP  (first-time configuration)"
    echo "    cc setup-teams     Info on Claude Teams OAuth"
    echo "    cc setup-direct    Configure Anthropic API key"
    echo "    cc setup-bedrock   Configure AWS credentials"
    echo "    cc setup-vertex    Authenticate with Google Cloud"
    echo "    cc setup-foundry   Configure Azure AI Foundry"
    echo "    cc setup-ollama    Configure local Ollama"
    echo ""
    echo "  PROVIDERS"
    echo "    cc teams      Claude Teams (OAuth browser login)  [default]"
    echo "    cc direct     Direct Anthropic API (API key)"
    echo "    cc bedrock    Amazon Bedrock (us-west-1)"
    echo "    cc vertex     Google Vertex AI"
    echo "    cc foundry    Azure AI Foundry"
    echo "    cc teamclaude          Local teamclaude reverse proxy (multi-account Teams)"
    echo "    cc teamclaude --mitm   MITM forward proxy (intercepts HTTPS, TUI activity feed)"
    echo "    cc ollama     Ollama local models (v0.14+)"
    echo "    cc ollama MODEL  Switch + set model (e.g. cc ollama deepseek-r1:70b)"
    echo ""
    echo "  MODEL TIER  (within current provider)"
    echo "    cc opus       Opus 5.5   — primary"
    echo "    cc opus45     Opus 4.5   — legacy fallback"
    echo "    cc sonnet     Sonnet 5.5 — fast + capable"
    echo "    cc sonnet45   Sonnet 4.5 — legacy; the Claude API retires it 2026-11-30"
    echo "    cc haiku      Haiku 5.5  — fastest, cheapest"
    echo ""
    echo "  Fast mode (/fast in Claude Code) is Opus-only: Opus 5.5 from v2.1.280; Opus 4.8 fast mode ends 2026-11-30."
    echo ""
    echo "  ACCOUNTS  (multi-account Teams rotation)"
    echo "    cc setup-accounts   Set up multiple Teams accounts"
    echo "    cc usage             Check all accounts (metadata)"
    echo "    cc usage --probe     Check all accounts (with API probe)"
    echo "    cc account           List available accounts"
    echo "    cc account NAME      Switch to a specific account"
    echo ""
    echo "  FLAGS  (anywhere in the arguments)"
    echo "    --json        One JSON object on stdout (status, version, usage, every switch); text goes to stderr"
    echo "    --dry-run     Show what a switch would change (backend, model, env.sh names, files); writes nothing"
    echo "                  e.g. cc --dry-run direct   cc haiku --dry-run --json"
    echo ""
    echo "  INFO"
    echo "    cc            Show current provider + model"
    echo "    cc status     Same as above"
    echo "    cc check      Test connectivity (free probes: teamclaude, ollama)"
    echo "    cc check --paid   Also probe direct/bedrock/vertex/foundry — paid probes bill real money"
    echo "    cc scan --paid    Claude model matrix (5 tiers × 5 providers) — paid probes bill real money"
    echo "    cc version    Show version"
    echo ""
    echo "  RATE LIMIT WORKFLOW"
    echo "    Hit Opus limits?   →  cc opus45  →  open new session"
    echo "    Need speed?        →  cc sonnet  →  open new session"
    echo "    Need cheapest?     →  cc haiku   →  open new session"
    echo "    Back to primary?   →  cc opus    →  open new session"
    echo "    All limits hit?    →  cc account team2  →  rotate account"
    echo ""
    ;;

  scan)
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    exec /usr/bin/python3 "${SCRIPT_DIR}/cc-scan" "$@"
    ;;

  usage)
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    shift
    [[ $CC_JSON -eq 1 ]] && set -- "$@" --json   # cc-usage has its own --json
    exec /usr/bin/python3 "${SCRIPT_DIR}/cc-usage" "$@"
    ;;

  account)
    name="${2:-}"
    if [[ -z "$name" ]]; then
      echo ""
      echo "  Current: ${CLAUDE_CONFIG_DIR:-~/.claude (default)}"
      echo ""
      echo "  Available accounts:"
      # List standalone accounts
      for d in "${CONFIG_DIR}/accounts/"*/; do
        [[ -d "$d" ]] && echo "    $(basename "$d")"
      done
      # List ccs profiles
      for d in "${HOME}/.ccs/instances/"*/; do
        [[ -d "$d" ]] && echo "    ccs:$(basename "$d")"
      done
      echo "    default  (~/.claude)"
      echo ""
      echo "  Usage: cc account <name>"
      echo ""
      exit 0
    fi
    # Resolve account directory
    acct_dir=""
    if [[ "$name" == "default" ]]; then
      acct_dir="${HOME}/.claude"
    elif [[ -d "${CC_REAL_CONFIG_DIR}/accounts/${name}" ]]; then
      acct_dir="${CC_REAL_CONFIG_DIR}/accounts/${name}"
    elif [[ "$name" == ccs:* && -d "${HOME}/.ccs/instances/${name#ccs:}" ]]; then
      acct_dir="${HOME}/.ccs/instances/${name#ccs:}"
    elif [[ -d "${HOME}/.ccs/instances/${name}" ]]; then
      acct_dir="${HOME}/.ccs/instances/${name}"
    else
      echo "  ✗ Account '${name}' not found." >&2
      echo "  Run 'cc account' to list available accounts." >&2
      exit 1
    fi
    # Write CLAUDE_CONFIG_DIR into env.sh: every earlier export of it is dropped and one is appended, quoted, never
    # through sed. The `unset CLAUDE_CONFIG_DIR` line _write_env writes is not an export: an older cc took it for one
    # and appended nothing, so the switch did nothing (xreview #15 r1 #7).
    # A failed read of env.sh fails the switch: grep's 1 means no line was kept, 2 an error; an error must not leave
    # env.sh holding only the account line (xreview #15 r2 #3).
    if _acct_tmp=$(mktemp "${ENV_FILE}.XXXXXX"); then
      _g=1
      if [[ -e "$ENV_FILE" ]]; then grep -v '^export CLAUDE_CONFIG_DIR=' -- "$ENV_FILE" > "$_acct_tmp"; _g=$?; fi
      if [[ $_g -le 1 ]] && printf 'export CLAUDE_CONFIG_DIR=%q\n' "$acct_dir" >> "$_acct_tmp" \
         && chmod 600 "$_acct_tmp" && mv -f -- "$_acct_tmp" "$ENV_FILE"; then :
      else rm -f -- "$_acct_tmp"; _cc_failed=1; fi
    else
      _cc_failed=1
    fi
    echo ""
    echo "  → Account: ${name} (${acct_dir})"
    if [[ "${CC_AUTO_SOURCE:-}" != "1" ]]; then
      echo "    Run: source ~/.config/claude-code/env.sh   (or open a new terminal)"
    fi
    echo ""
    ;;

  setup-accounts)
    echo ""
    echo "  Multi-Account Setup"
    echo "  ───────────────────"
    echo ""
    echo "  This sets up isolated Claude accounts for rotating through rate limits."
    echo "  Each account gets its own OAuth token and usage quota."
    echo ""
    ACCOUNTS_BASE="${CONFIG_DIR}/accounts"
    # a failure (the accounts dir, a count that is not a number, an account dir, a login) reaches the exit status;
    # the loop still goes on to the next account, and the end says the setup is incomplete
    if ! mkdir -p "$ACCOUNTS_BASE"; then
      echo "  ✗ cannot make ${ACCOUNTS_BASE}"; _cc_failed=1
    else
      read -p "  How many accounts to set up? [6] " count
      count="${count:-6}"
      echo ""
      if ! [[ "$count" =~ ^[0-9]+$ ]]; then
        echo "  ✗ the account count is not a number: ${count}"; _cc_failed=1
      else
        for i in $(seq 1 "$count"); do
          read -p "  Name for account ${i} [team${i}]: " aname
          aname="${aname:-team${i}}"
          acct_path="${ACCOUNTS_BASE}/${aname}"
          if [[ -d "$acct_path" && -f "${acct_path}/.credentials.json" ]]; then
            echo "    ✓ ${aname} already exists ($(basename "$acct_path"))"
          elif ! mkdir -p "$acct_path"; then
            echo "    ✗ cannot make ${acct_path}"; _cc_failed=1
          else
            echo "    Created ${acct_path}"
            echo "    → Authenticate now? This opens a browser window."
            read -p "    Auth ${aname}? [Y/n] " do_auth
            if [[ ! "$do_auth" =~ ^[Nn]$ ]]; then
              echo "    Opening browser for ${aname}..."
              if ! CLAUDE_CONFIG_DIR="$acct_path" claude /login 2>/dev/null; then
                echo "    ⚠ Auth failed or claude not in PATH. Auth manually:"; _cc_failed=1
              fi
              echo "    CLAUDE_CONFIG_DIR=${acct_path} claude"
            fi
          fi
          echo ""
        done
      fi
    fi
    if [[ $_cc_failed -eq 0 ]]; then
      echo "  Done! Check status: cc usage"
      echo "  Switch account:     cc account team1"
    else
      echo "  ✗ Setup incomplete (see above)"
    fi
    echo ""
    ;;

  version)
    if [[ $CC_JSON -eq 1 ]]; then
      CC_J_VERSION="$CC_VERSION" python3 -c 'import json, os; print(json.dumps({"version": os.environ["CC_J_VERSION"]}))' \
        || _cc_failed=1
    else
      echo "claude-code-switcher v${CC_VERSION}"
    fi
    ;;

  *)
    echo "  Unknown: ${CMD}. Run 'cc help'." >&2
    exit 1
    ;;
esac

# ── After a switch: the dry-run plan, or the --json result ────────────────────
if [[ $_cc_failed -ne 0 ]]; then
  if [[ $CC_DRY -eq 1 ]]; then echo "cc --dry-run: this switch would fail (see above); nothing was written" >&2
  elif [[ $_cc_writes == 1 ]]; then echo "cc: the switch did not complete (see above)" >&2
  else echo "cc: ${CMD:-status} failed (see above)" >&2; fi
  exit 1
fi
if [[ $CC_DRY -eq 1 ]]; then
  _dry_report >&3 || { echo "cc: the dry-run report failed; nothing was written" >&2; exit 1; }
elif [[ $CC_JSON -eq 1 && $_cc_writes == 1 ]]; then
  _result_json >&3 || { echo "cc: the switch was made, but its JSON result could not be produced" >&2; exit 1; }
fi
