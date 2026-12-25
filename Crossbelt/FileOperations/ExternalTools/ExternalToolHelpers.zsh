# crossbelt_temp_path [extension]
# Return a path in the temporary directory that Crossbelt cleans up after this run.
crossbelt_temp_path() {
    local suffix="${1#.}"
    if [[ -z "$CROSSBELT_TEMP_DIR" || "$suffix" == */* ]]; then
        print -ru2 -- 'crossbelt_temp_path requires a Crossbelt run and an extension without a slash.'
        return 1
    fi

    local folder
    folder=$(/usr/bin/mktemp -d "$CROSSBELT_TEMP_DIR/output.XXXXXXXX") || return 1
    print -r -- "$folder/result${suffix:+.$suffix}"
}

# crossbelt_save_output source-file desired-path
# Copy the result without overwriting an existing file and print the final path.
crossbelt_save_output() {
    if (( $# != 2 )) || [[ ! -f "$1" || ! -r "$1" || -z "$2" ]]; then
        print -ru2 -- 'Usage: crossbelt_save_output source-file desired-path'
        return 1
    fi
    zmodload zsh/system || return 1

    local source_file="$1" output="${2:a}"
    local folder="${output:h}" name="${output:t}"
    local base="$name" suffix='' output_fd
    local -i number=1
    if [[ "$name" == ?*.* ]]; then
        base="${name:r}"
        suffix=".${name:e}"
    fi

    while true; do
        if [[ ! -e "$output" && ! -L "$output" ]]; then
            if sysopen -w -o creat,excl -u output_fd "$output"; then break; fi
            [[ -e "$output" || -L "$output" ]] || return 1
        fi
        (( number += 1 ))
        output="$folder/$base $number$suffix"
    done

    if ! /bin/cat -- "$source_file" >&$output_fd; then
        exec {output_fd}>&-
        /bin/rm -f -- "$output"
        return 1
    fi
    exec {output_fd}>&-
    print -r -- "$output"
}
