# filetor_meta_each_file function [argument ...]
# The function receives the file path first and any extra arguments after it.
filetor_meta_each_file() {
    (( $# )) || return 2
    [[ -r "$FILETOR_META_FILES" ]] || return 2
    local handler="$1" id file_path exit_status REPLY manifest_fd
    shift
    exec {manifest_fd}<"$FILETOR_META_FILES" || return 2
    local -a _filetor_meta_entries
    while IFS= read -r -d '' -u "$manifest_fd" id && IFS= read -r -d '' -u "$manifest_fd" file_path; do
        _filetor_meta_entries=()
        if "$handler" "$file_path" "$@" >&2; then exit_status=0
        else exit_status=$?
        fi
        _filetor_meta_quote "$id"
        if (( exit_status == 0 )); then
            print -r -- "{\"id\":$REPLY,\"_filetorMeta\":[${(j:,:)_filetor_meta_entries}]}"
        else
            print -r -- "{\"id\":$REPLY,\"error\":\"Extractor exited with status $exit_status.\"}"
        fi
    done
    exec {manifest_fd}<&-
}

# Set a scalar field or append an element to a list field.
filetor_meta_set() { _filetor_meta_append set "$@"; }
filetor_meta_add() { _filetor_meta_append add "$@"; }

_filetor_meta_append() {
    (( $# == 3 && ${+_filetor_meta_entries} )) || return 2
    local REPLY name
    _filetor_meta_quote "$2"
    name="$REPLY"
    _filetor_meta_quote "$3"
    _filetor_meta_entries+=("[\"$1\",$name,$REPLY]")
}

_filetor_meta_quote() {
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
