#!/usr/bin/env bash
# Collects ngx-isonim performance metrics for CI benchmark tracking.
# Output format: JSON array compatible with github-action-benchmark.
#
# Metrics:
#   - Module .so size (customSmallerIsBetter)
#   - Response sizes for /hello and /tasks endpoints (customSmallerIsBetter)
#
# Usage:
#   ./scripts/collect-metrics.sh              # All metrics
#   ./scripts/collect-metrics.sh --module     # Module size only
#   ./scripts/collect-metrics.sh --responses  # Response sizes only
#
# --responses measures a running server at $NGX_ISONIM_URL (default
# http://localhost:8088); scripts/bench-responses.sh starts one and runs it.
# Every mode exits 1, printing nothing on stdout, when a metric could not be
# measured.

set -euo pipefail

MODE="${1:---all}"

# Format bytes to human-readable string.
format_bytes() {
  local bytes=$1
  local unit_divisor=1
  local unit_suffix="B"
  local tenths=0

  if ((bytes >= 1073741824)); then
    unit_divisor=1073741824
    unit_suffix="GB"
  elif ((bytes >= 1048576)); then
    unit_divisor=1048576
    unit_suffix="MB"
  elif ((bytes >= 1024)); then
    unit_divisor=1024
    unit_suffix="KB"
  else
    printf "%d B" "$bytes"
    return
  fi

  tenths=$(((bytes * 10 + (unit_divisor / 2)) / unit_divisor))
  printf "%d.%d %s" "$((tenths / 10))" "$((tenths % 10))" "$unit_suffix"
}

# Output a single metric in JSON format.
# Args: name, value, unit, extra, is_first
output_metric() {
  local name=$1
  local value=$2
  local unit=$3
  local extra=$4
  local is_first=$5

  if [[ "$is_first" != "true" ]]; then
    printf ",\n"
  fi

  printf '  {\n'
  printf '    "name": "%s",\n' "$name"
  printf '    "unit": "%s",\n' "$unit"
  printf '    "value": %s,\n' "$value"
  printf '    "extra": "%s"\n' "$extra"
  printf '  }'
}

# Get file size in bytes (cross-platform).
get_file_size() {
  local file=$1
  if [[ ! -f "$file" ]]; then
    echo "0"
    return
  fi
  stat -c %s "$file" 2>/dev/null || stat -f %z "$file" 2>/dev/null || echo "0"
}

# Both collectors measure everything first and print the JSON array only when
# every metric was measured.  A missing module or an endpoint that does not
# answer fails the run (exit 1, nothing on stdout): an empty or partial array
# would be published as a benchmark result that measured nothing.

collect_module_size() {
  local module_so=""

  # Try Nix build result first, then common build output locations
  if [[ -f "result/lib/ngx_http_isonim_module.so" ]]; then
    module_so="result/lib/ngx_http_isonim_module.so"
  elif [[ -n "${NGX_ISONIM_MODULE:-}" ]] && [[ -f "$NGX_ISONIM_MODULE" ]]; then
    module_so="$NGX_ISONIM_MODULE"
  elif [[ -f "ngx_http_isonim_module.so" ]]; then
    module_so="ngx_http_isonim_module.so"
  fi

  if [[ -z "$module_so" ]]; then
    echo "Error: Module .so not found. Run 'nix build' first." >&2
    return 1
  fi

  local size
  size=$(get_file_size "$module_so")
  if [[ "$size" -le 0 ]]; then
    echo "Error: Module $module_so is empty or unreadable." >&2
    return 1
  fi

  echo "["
  output_metric "ngx-isonim-module-size" "$size" "bytes" "$(format_bytes "$size") (ngx_http_isonim_module.so)" "true"
  echo ""
  echo "]"
}

# Prints the size in bytes of a successful (2xx) response to $1, or fails.
response_size() {
  curl -sf -o /dev/null -w '%{size_download}' "$1"
}

collect_response_sizes() {
  local base_url="${NGX_ISONIM_URL:-http://localhost:8088}"
  local hello_size tasks_size

  # /hello and /tasks are the production module's apps (src/apps.nim).
  if ! hello_size=$(response_size "$base_url/hello") || [[ "$hello_size" -le 0 ]]; then
    echo "Error: Could not fetch /hello from $base_url. Is nginx running?" >&2
    return 1
  fi
  if ! tasks_size=$(response_size "$base_url/tasks") || [[ "$tasks_size" -le 0 ]]; then
    echo "Error: Could not fetch /tasks from $base_url. Is nginx running?" >&2
    return 1
  fi

  echo "["
  output_metric "ngx-isonim-response-hello" "$hello_size" "bytes" "$(format_bytes "$hello_size") (/hello SSR response)" "true"
  output_metric "ngx-isonim-response-tasks" "$tasks_size" "bytes" "$(format_bytes "$tasks_size") (/tasks SSR response)" "false"
  echo ""
  echo "]"
}

case "$MODE" in
  --module)
    collect_module_size
    ;;
  --responses)
    collect_response_sizes
    ;;
  --all)
    module_json=$(collect_module_size)
    response_json=$(collect_response_sizes)

    echo "["
    echo "$module_json" | sed '1d;$d'
    echo ","
    echo "$response_json" | sed '1d;$d'
    echo "]"
    ;;
  --help|-h)
    echo "Usage: $0 [--module|--responses|--all]"
    exit 0
    ;;
  *)
    echo "Error: Unknown option: $MODE" >&2
    echo "Usage: $0 [--module|--responses|--all]" >&2
    exit 1
    ;;
esac
