# Resolve the single authoritative registry without duplicating port/count rules.
resolve_flow_plan(){
    uv run --offline --no-project python -B "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/flow-plan.py" "$1"
}
