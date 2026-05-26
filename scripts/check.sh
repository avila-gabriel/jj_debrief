#!/usr/bin/env sh
set -eu

root_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
env_file="$root_dir/.envrc"

if [ ! -f "$env_file" ]; then
  echo "error: missing .envrc" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
. "$env_file"
set +a

SKILL_NAME="${SKILL_NAME:-${JJ_ALIAS_NAME:-}}"
JJ_ALIAS_CONFIG_FILE="${JJ_ALIAS_CONFIG_FILE:-jj-alias.toml}"

required_vars="
JJ_ALIAS_NAME
JJ_ALIAS_CONFIG_FILE
SKILL_NAME
SKILL_DESCRIPTION
"

for var_name in $required_vars; do
  eval "value=\${$var_name:-}"
  if [ -z "$value" ]; then
    echo "error: missing required value in .envrc: $var_name" >&2
    exit 1
  fi
done

case "$JJ_ALIAS_NAME" in
  *[!a-z0-9-]* | "" | -* | *-)
    echo "error: JJ_ALIAS_NAME must be lower-kebab-case" >&2
    echo "received: $JJ_ALIAS_NAME" >&2
    exit 1
    ;;
esac

case "$SKILL_NAME" in
  *[!a-z0-9-]* | "" | -* | *-)
    echo "error: SKILL_NAME must be lower-kebab-case" >&2
    echo "received: $SKILL_NAME" >&2
    exit 1
    ;;
esac

case "$JJ_ALIAS_CONFIG_FILE" in
  /*)
    alias_config_file="$JJ_ALIAS_CONFIG_FILE"
    ;;
  *)
    alias_config_file="$root_dir/$JJ_ALIAS_CONFIG_FILE"
    ;;
esac

if [ ! -f "$alias_config_file" ]; then
  echo "error: missing jj alias config file: $JJ_ALIAS_CONFIG_FILE" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
cleanup() {
  rm -rf "$tmp_dir"
}
trap cleanup EXIT INT HUP TERM

alias_value=$(
  XDG_CONFIG_HOME="$tmp_dir/config" jj --config-file "$alias_config_file" config get "aliases.$JJ_ALIAS_NAME"
)
JJ_ALIAS_TOML=$(cat "$alias_config_file")
export JJ_ALIAS_TOML

XDG_CONFIG_HOME="$tmp_dir/config" jj config set --user "aliases.$JJ_ALIAS_NAME" "$alias_value"
XDG_CONFIG_HOME="$tmp_dir/config" jj config get "aliases.$JJ_ALIAS_NAME" >/dev/null

if [ -n "${JJ_ALIAS_SMOKE_ARGS:-}" ]; then
  # Intentionally allow word splitting so simple smoke args such as "--help" work.
  # shellcheck disable=SC2086
  XDG_CONFIG_HOME="$tmp_dir/config" jj "$JJ_ALIAS_NAME" $JJ_ALIAS_SMOKE_ARGS >/dev/null
fi

validate_debrief_alias() {
  repo_dir="$tmp_dir/repo"

  (
    cd "$tmp_dir"
    XDG_CONFIG_HOME="$tmp_dir/config" jj config set --user user.name "Test User"
    XDG_CONFIG_HOME="$tmp_dir/config" jj config set --user user.email "test@example.com"
  )
  XDG_CONFIG_HOME="$tmp_dir/config" jj git init "$repo_dir" >/dev/null 2>&1

  (
    cd "$repo_dir"

    printf 'Original goal\n- Existing plan\n' \
      | XDG_CONFIG_HOME="$tmp_dir/config" jj describe --stdin >/dev/null 2>&1

    XDG_CONFIG_HOME="$tmp_dir/config" jj "$JJ_ALIAS_NAME" "$(cat <<'DEBRIEF'
- Blockers / limitations: None noted.
- Differences from goal: None noted.
- Left for later: Follow the existing plan.
- Risks / surprises: None noted.
DEBRIEF
    )" >/dev/null 2>&1

    description=$(XDG_CONFIG_HOME="$tmp_dir/config" jj log -r @ --no-graph --color never -T description)
    expected='Original goal
- Existing plan

## Debrief
- Blockers / limitations: None noted.
- Differences from goal: None noted.
- Left for later: Follow the existing plan.
- Risks / surprises: None noted.'

    if [ "$description" != "$expected" ]; then
      echo "error: jj debrief did not write the expected description" >&2
      exit 1
    fi

    XDG_CONFIG_HOME="$tmp_dir/config" jj "$JJ_ALIAS_NAME" "$(cat <<'DEBRIEF'
- Blockers / limitations: None noted.
- Differences from goal: None noted.
- Left for later: None noted.
- Risks / surprises: Replacement stayed singular.
DEBRIEF
    )" >/dev/null 2>&1

    description=$(XDG_CONFIG_HOME="$tmp_dir/config" jj log -r @ --no-graph --color never -T description)
    debrief_count=$(printf '%s\n' "$description" | grep -c '^## Debrief$' || true)

    if [ "$debrief_count" != "1" ]; then
      echo "error: jj debrief created duplicate Debrief sections" >&2
      exit 1
    fi

    expected='Original goal
- Existing plan

## Debrief
- Blockers / limitations: None noted.
- Differences from goal: None noted.
- Left for later: None noted.
- Risks / surprises: Replacement stayed singular.'

    if [ "$description" != "$expected" ]; then
      echo "error: jj debrief did not replace the existing Debrief section" >&2
      exit 1
    fi

    if XDG_CONFIG_HOME="$tmp_dir/config" jj "$JJ_ALIAS_NAME" "## Debrief" >/dev/null 2>&1; then
      echo "error: jj debrief accepted an explicit heading" >&2
      exit 1
    fi
  )

  if (
    cd "$tmp_dir"
    XDG_CONFIG_HOME="$tmp_dir/config" jj "$JJ_ALIAS_NAME" "body" >/dev/null 2>&1
  ); then
    echo "error: jj debrief succeeded outside a jj repository" >&2
    exit 1
  fi
}

if [ "$JJ_ALIAS_NAME" = "debrief" ]; then
  validate_debrief_alias
fi

CODEX_SKILLS_DIR="$tmp_dir/skills" sh "$root_dir/scripts/install-codex-skill.sh" "$SKILL_NAME" "$root_dir/codex_skill" >/dev/null

if grep -R '{{' "$tmp_dir/skills/$SKILL_NAME" >/dev/null 2>&1; then
  echo "error: rendered skill still contains template placeholders" >&2
  exit 1
fi

echo "Alias and skill template are valid."
