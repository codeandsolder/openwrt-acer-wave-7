# Create a fresh evidence directory for a canonical trial root and output.
# Never reuse a previous run or require callers to initialize a new image.
create_trial_output(){
    local root=$1 output=$2 evidence="$1/harness-verification"
    [[ -d $root && ! -L $root && -O $root &&
       "$(dirname "$output")" == "$evidence" ]] || fail 'trial output path'
    if [[ ! -e $evidence && ! -L $evidence ]]; then
        mkdir -m 700 "$evidence" || fail 'create evidence root'
    fi
    [[ -d $evidence && ! -L $evidence && -O $evidence ]] || fail 'evidence root identity'
    mkdir -m 700 "$output" || fail 'output must be new'
}
