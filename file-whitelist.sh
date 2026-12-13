#!/usr/bin/env bash
set -euo pipefail

WHITELIST_FILE_NAME=".file-whitelist"
INDENTATION_WIDTH=4
NOT_ALLOWED="not allowed by the whitelist"

root_directory="."
quiet_mode=false
allow_empty=false
use_git_ignore=false

exit_with_error() {
  printf '%s\n' "$1" >&2
  exit 2
}

while (( $# > 0 )); do
  case "$1" in
    --root)
      (( $# >= 2 )) || exit_with_error "unrecognised argument --root"
      root_directory="$2"
      shift 2
      ;;
    --quiet)
      quiet_mode=true
      shift
      ;;
    --allow-empty)
      allow_empty=true
      shift
      ;;
    --use-git-ignore)
      use_git_ignore=true
      shift
      ;;
    *)
      exit_with_error "unrecognised argument $1"
      ;;
  esac
done

working_directory="$(mktemp -d)"
trap 'rm -rf "$working_directory"' EXIT

paths_with_nul="$working_directory/paths.nul"
paths_by_line="$working_directory/paths.txt"
git_errors="$working_directory/git.err"
violations_file="$working_directory/violations"
unused_file="$working_directory/unused"
whitelists_file="$working_directory/whitelists"

: > "$violations_file"
: > "$unused_file"

root_whitelist_path="$root_directory/$WHITELIST_FILE_NAME"
if [[ ! -f $root_whitelist_path ]]; then
  exit_with_error "no whitelist file at $root_whitelist_path"
fi

list_repository_paths() {
  if git -C "$root_directory" rev-parse --git-dir > /dev/null 2>&1; then
    local git_arguments
    git_arguments=(ls-files --cached --others -z)
    if [[ $use_git_ignore == true ]]; then
      git_arguments+=(--exclude-standard)
    fi

    if ! git -C "$root_directory" "${git_arguments[@]}" > "$paths_with_nul" 2> "$git_errors"; then
      exit_with_error "$root_directory: $(head -n 3 "$git_errors" | tr '\n' ' ')"
    fi
  else
    if [[ $use_git_ignore == true ]]; then
      exit_with_error "--use-git-ignore needs a git repository, and $root_directory is not inside one"
    fi

    ( cd "$root_directory" && find . -name .git -prune -o -type f -print0 ) > "$paths_with_nul"
  fi

  tr '\0' '\n' < "$paths_with_nul" | sed 's|^\./||' > "$paths_by_line"

  local record_count line_count
  record_count="$(tr -dc '\0' < "$paths_with_nul" | wc -c | tr -d ' ')"
  line_count="$(wc -l < "$paths_by_line" | tr -d ' ')"
  if [[ $record_count != "$line_count" ]]; then
    exit_with_error "a repository path contains a newline, which this tool cannot report on"
  fi
}

translate_segment_to_regex() {
  printf '%s' "$1" | sed -e 's/[]\\.^$+(){}|[]/\\&/g' -e 's/\*/[^\/]*/g' -e 's/?/[^\/]/g'
}

flatten_whitelist() {
  local whitelist_file_path="$1"
  local rules_path="$2"

  local line_texts line_numbers depths patterns directory_flags
  line_texts=()
  line_numbers=()
  depths=()
  patterns=()
  directory_flags=()

  local line_text line_number=0
  while IFS= read -r line_text || [[ -n $line_text ]]; do
    line_number=$(( line_number + 1 ))
    if [[ -z ${line_text//[[:space:]]/} ]]; then
      continue
    fi
    line_texts+=("$line_text")
    line_numbers+=("$line_number")
  done < "$whitelist_file_path"

  local entry_count=${#line_texts[@]}
  local validation_index validated_line validated_leading_spaces
  for (( validation_index = 0; validation_index < entry_count; validation_index++ )); do
    validated_line="${line_texts[validation_index]}"
    validated_leading_spaces="${validated_line%%[^ ]*}"
    if (( ${#validated_leading_spaces} % INDENTATION_WIDTH != 0 )); then
      exit_with_error "Invalid indentation on line ${line_numbers[validation_index]}: found ${#validated_leading_spaces}, expected a multiple of $INDENTATION_WIDTH."
    fi
  done
  local previous_depth=-1
  local index

  for (( index = 0; index < entry_count; index++ )); do
    line_text="${line_texts[index]}"
    line_number="${line_numbers[index]}"

    if [[ $line_text == *$'\t'* ]]; then
      exit_with_error "$whitelist_file_path: line $line_number: tabs are not allowed"
    fi

    local leading_spaces="${line_text%%[^ ]*}"
    local indentation_width=${#leading_spaces}

    local entry_text="${line_text#"$leading_spaces"}"
    entry_text="${entry_text%"${entry_text##*[! ]}"}"

    local is_directory=false
    if [[ $entry_text == */ ]]; then
      is_directory=true
      entry_text="${entry_text%/}"
    fi

    if [[ -z $entry_text ]]; then
      exit_with_error "$whitelist_file_path: line $line_number: entry has no name"
    fi
    if [[ $entry_text == */* ]]; then
      exit_with_error "$whitelist_file_path: line $line_number: a name may not contain a slash"
    fi
    if [[ $entry_text == *:* ]]; then
      exit_with_error "$whitelist_file_path: line $line_number: a name may not contain a colon; entries are plain names, not mapping keys"
    fi

    local depth=$(( indentation_width / INDENTATION_WIDTH ))
    if (( depth > previous_depth + 1 )); then
      exit_with_error "$whitelist_file_path: line $line_number: indented more than one level deeper than the entry above"
    fi

    depths+=("$depth")
    patterns+=("$entry_text")
    directory_flags+=("$is_directory")
    previous_depth=$depth
  done

  local stack_patterns stack_directory_flags
  stack_patterns=()
  stack_directory_flags=()

  for (( index = 0; index < entry_count; index++ )); do
    local current_depth="${depths[index]}"
    local current_pattern="${patterns[index]}"
    local current_is_directory="${directory_flags[index]}"
    line_number="${line_numbers[index]}"

    if (( current_depth > 0 )); then
      local parent_index=$(( current_depth - 1 ))
      if [[ ${stack_patterns[parent_index]} == '**' ]]; then
        exit_with_error "$whitelist_file_path: line $line_number: ** cannot have children"
      fi
      if [[ ${stack_directory_flags[parent_index]} != true ]]; then
        exit_with_error "$whitelist_file_path: line $line_number: ${stack_patterns[parent_index]} is a file and cannot have children"
      fi
    fi

    local has_children=false
    if (( index + 1 < entry_count )) && (( ${depths[index+1]} > current_depth )); then
      has_children=true
    fi

    if [[ $has_children != true ]] && [[ $current_is_directory == true ]]; then
      exit_with_error "Invalid directory on line $line_number: expected at least one child"
    fi

    if [[ $has_children == true ]]; then
      stack_patterns[current_depth]="$current_pattern"
      stack_directory_flags[current_depth]="$current_is_directory"
      continue
    fi

    local display_pattern=""
    local regex="^"
    local segment_index
    for (( segment_index = 0; segment_index < current_depth; segment_index++ )); do
      display_pattern="$display_pattern${stack_patterns[segment_index]}/"
      regex="$regex$(translate_segment_to_regex "${stack_patterns[segment_index]}")/"
    done

    if [[ $current_pattern == '**' ]]; then
      display_pattern="$display_pattern$current_pattern"
      regex="$regex.+\$"
    else
      display_pattern="$display_pattern$current_pattern"
      regex="$regex$(translate_segment_to_regex "$current_pattern")\$"
    fi

    printf '%s\t%s\t%s\n' "$line_number" "$display_pattern" "$regex" >> "$rules_path"
  done
}

check_whitelist() {
  local whitelist_path="$1"
  local directory_prefix="$2"
  local whitelist_index="$3"

  local rules_path="$working_directory/rules.$whitelist_index"
  local governed_path="$working_directory/governed.$whitelist_index"
  local regexes_path="$working_directory/regexes.$whitelist_index"
  local unmatched_path="$working_directory/unmatched.$whitelist_index"

  : > "$rules_path"
  flatten_whitelist "$root_directory/$whitelist_path" "$rules_path"

  awk -v prefix="$directory_prefix" \
    'index($0, prefix) == 1 { print substr($0, length(prefix) + 1) }' \
    "$paths_by_line" > "$governed_path"

  cut -f3 "$rules_path" | grep -v '^$' > "$regexes_path" || true

  if [[ -s $regexes_path ]]; then
    grep -v -E -f "$regexes_path" "$governed_path" > "$unmatched_path" || true
  else
    cp "$governed_path" "$unmatched_path"
  fi

  awk -v prefix="$directory_prefix" '{ print prefix $0 }' "$unmatched_path" >> "$violations_file"

  local rule_line_number rule_display rule_regex
  while IFS=$'\t' read -r rule_line_number rule_display rule_regex; do
    if [[ -z $rule_regex ]] || ! grep -q -E "$rule_regex" "$governed_path"; then
      printf '%s\t%s\t%s\n' "$whitelist_path" "$rule_line_number" "$rule_display" >> "$unused_file"
    fi
  done < "$rules_path"
}

list_repository_paths

printf '%s\t%s\n' "$WHITELIST_FILE_NAME" "" > "$whitelists_file"
awk -v name="$WHITELIST_FILE_NAME" '
  {
    segment_count = split($0, segments, "/")
    if (segment_count > 1 && segments[segment_count] == name) {
      print $0 "\t" substr($0, 1, length($0) - length(name))
    }
  }
' "$paths_by_line" >> "$whitelists_file"

whitelist_index=0
while IFS=$'\t' read -r whitelist_path directory_prefix; do
  whitelist_index=$(( whitelist_index + 1 ))
  check_whitelist "$whitelist_path" "$directory_prefix" "$whitelist_index"
done < "$whitelists_file"

sorted_violations="$working_directory/violations.sorted"
sort -u "$violations_file" > "$sorted_violations"
violation_count="$(wc -l < "$sorted_violations" | tr -d ' ')"

while IFS= read -r violating_path; do
  printf '%s: %s\n' "$violating_path" "$NOT_ALLOWED"
done < "$sorted_violations"

unused_count=0
if [[ $allow_empty != true ]]; then
  sorted_unused="$working_directory/unused.sorted"
  sort -t$'\t' -k1,1 -k2,2n "$unused_file" > "$sorted_unused"
  unused_count="$(wc -l < "$sorted_unused" | tr -d ' ')"
  while IFS=$'\t' read -r unused_whitelist unused_line unused_pattern; do
    printf '%s:%s: %s matches nothing\n' "$unused_whitelist" "$unused_line" "$unused_pattern"
  done < "$sorted_unused"
fi

path_count="$(wc -l < "$paths_by_line" | tr -d ' ')"
if [[ $quiet_mode != true ]]; then
  printf 'checked %s entries against %s whitelists, %s not allowed, %s matching nothing\n' \
    "$path_count" "$whitelist_index" "$violation_count" "$unused_count" >&2
fi

if (( violation_count > 0 )) || (( unused_count > 0 )); then
  exit 1
fi
exit 0
