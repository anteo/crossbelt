# crossbelt_meta_each function [argument ...]
# The function receives the file path first and any extra arguments after it.
crossbelt_meta_each() {
    (( $# )) || return 2
    [[ -r "$CROSSBELT_META_FILES" ]] || return 2
    local handler="$1" id file_path exit_status REPLY manifest_fd
    shift
    exec {manifest_fd}<"$CROSSBELT_META_FILES" || return 2
    local -a _crossbelt_meta_entries
    while IFS= read -r -d '' -u "$manifest_fd" id && IFS= read -r -d '' -u "$manifest_fd" file_path; do
        _crossbelt_meta_entries=()
        if "$handler" "$file_path" "$@" >&2; then exit_status=0
        else exit_status=$?
        fi
        _crossbelt_meta_quote "$id"
        if (( exit_status == 0 )); then
            print -r -- "{\"id\":$REPLY,\"_crossbeltMeta\":[${(j:,:)_crossbelt_meta_entries}]}"
        else
            print -r -- "{\"id\":$REPLY,\"error\":\"Extractor exited with status $exit_status.\"}"
        fi
    done
    exec {manifest_fd}<&-
}

# Set a scalar field or append an element to a list field.
crossbelt_meta_set() { _crossbelt_meta_append set "$@"; }
crossbelt_meta_add() { _crossbelt_meta_append add "$@"; }

_crossbelt_meta_append() {
    (( $# == 3 && ${+_crossbelt_meta_entries} )) || return 2
    local REPLY name
    _crossbelt_meta_quote "$2"
    name="$REPLY"
    _crossbelt_meta_quote "$3"
    _crossbelt_meta_entries+=("[\"$1\",$name,$REPLY]")
}

_crossbelt_meta_quote() {
    local value="$1" escape character
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    if [[ "$value" == *[[:cntrl:]]* ]]; then
        local -i code
        for (( code = 0; code < 32; ++code )); do
            printf -v escape '\\u%04x' "$code"
            printf -v character '%b' "$escape"
            value=${value//${character}/${escape}}
        done
    fi
    REPLY="\"$value\""
}
