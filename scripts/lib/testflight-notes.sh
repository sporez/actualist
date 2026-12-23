# Shared TestFlight-Note parsing and validation. Sourced, not executed.

_testflight_notes_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TESTFLIGHT_NOTES_ROOT="$(cd "${_testflight_notes_lib_dir}/../.." && pwd)"
TESTFLIGHT_TOPICS_FILE="${TESTFLIGHT_TOPICS_FILE:-$TESTFLIGHT_NOTES_ROOT/config/testflight/topics.txt}"
TESTFLIGHT_NOTE_MAX_CHARS="${TESTFLIGHT_NOTE_MAX_CHARS:-400}"

testflight_load_topics() {
  [[ -f "$TESTFLIGHT_TOPICS_FILE" ]] || return 1
  grep -E '^[a-z][a-z0-9-]*$' "$TESTFLIGHT_TOPICS_FILE"
}

testflight_topic_is_allowed() {
  local topic="$1"
  [[ -n "$topic" ]] || return 1
  testflight_load_topics | grep -Fxq -- "$topic"
}

# Reads commit-message bodies on stdin. Prints "topic<TAB>note".
# Topic is empty when the trailer has no valid [lowercase-kebab] prefix.
testflight_extract_notes() {
  awk '
    match($0, /^[[:space:]]*TestFlight-Note:[[:space:]]*/) {
      note = substr($0, RLENGTH + 1)
      sub(/[[:space:]]+$/, "", note)
      if (note == "") next
      topic = ""
      if (match(note, /^\[[a-z][a-z0-9-]*\][[:space:]]+/)) {
        topic = substr(note, 2, index(note, "]") - 2)
        note = substr(note, RLENGTH + 1)
      }
      print topic "\t" note
    }
  '
}

testflight_note_lines() {
  git log --no-merges --format='%B' "$1" | testflight_extract_notes
}

# Split an extract line without using `read` IFS, which strips a leading tab
# and would drop untagged notes printed as "\\tthe note".
testflight_split_note_line() {
  local line="$1"
  if [[ "$line" == *$'\t'* ]]; then
    _tf_topic="${line%%$'\t'*}"
    _tf_note="${line#*$'\t'}"
  else
    _tf_topic=""
    _tf_note="$line"
  fi
}

testflight_note_is_instructional() {
  local note="$1"
  printf '%s\n' "$note" | grep -Eq \
    '^(Try|Say|Search|Open|In Shortcuts|Confirm|Verify|Force-quit|Tap)[[:space:]]' \
    && return 0
  printf '%s\n' "$note" | grep -Eiq \
    '(^|[[:space:]])(and |then )?confirm[[:space:]]' \
    && return 0
  printf '%s\n' "$note" | grep -Eiq \
    '(^|[[:space:]])verify (the|that|it)[[:space:]]' \
    && return 0
  return 1
}

testflight_note_has_required_verb() {
  case "$1" in
    Added\ *|Fixed\ *|Improved\ *|Moved\ *|Renamed\ *|Removed\ *|Combined\ *)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Tagged, public-facing changelog line. Untagged, instructional, and
# verb-less notes stay out of What to Test.
testflight_note_is_publishable() {
  local topic="$1"
  local note="$2"
  [[ -n "$topic" ]] || return 1
  testflight_note_has_required_verb "$note" || return 1
  if testflight_note_is_instructional "$note"; then
    return 1
  fi
  return 0
}

testflight_lint_extracted_note() {
  local source_label="$1"
  local topic="$2"
  local note="$3"
  local status=0

  if [[ -z "$topic" ]]; then
    if [[ "$note" == \[* ]]; then
      echo "error: $source_label: topic prefix must be [lowercase-kebab] from config/testflight/topics.txt: $note" >&2
    else
      echo "error: $source_label: TestFlight-Note must start with [topic] from config/testflight/topics.txt: $note" >&2
    fi
    status=1
  elif ! testflight_topic_is_allowed "$topic"; then
    echo "error: $source_label: unknown TestFlight topic [$topic]; add a product surface to config/testflight/topics.txt or use an existing one" >&2
    status=1
  fi

  if ! testflight_note_has_required_verb "$note"; then
    echo "error: $source_label: note must start with Added, Fixed, Improved, Moved, Renamed, Removed, or Combined: $note" >&2
    status=1
  fi

  if testflight_note_is_instructional "$note"; then
    echo "error: $source_label: note describes a test script; write what changed, not Try/confirm/verify: $note" >&2
    status=1
  fi

  if [[ "${#note}" -gt "$TESTFLIGHT_NOTE_MAX_CHARS" ]]; then
    echo "error: $source_label: note is ${#note} characters; keep it at or under $TESTFLIGHT_NOTE_MAX_CHARS, ideally one short sentence: $note" >&2
    status=1
  fi

  return "$status"
}

# Lint one commit message. Empty notes are allowed (internal commit).
testflight_lint_message() {
  local source_label="$1"
  local message="$2"
  local status=0
  local topic note seen_topics="" line
  local note_count=0

  while IFS= read -r line; do
    testflight_split_note_line "$line"
    topic="$_tf_topic"
    note="$_tf_note"
    [[ -n "$note" ]] || continue
    note_count=$((note_count + 1))
    if [[ "$note_count" -eq 3 ]]; then
      echo "error: $source_label: three or more TestFlight-Note trailers; keep one, or two only for unrelated surfaces" >&2
      status=1
    fi
    if [[ -n "$topic" ]] && printf '%s\n' "$seen_topics" | grep -Fxq -- "$topic"; then
      echo "error: $source_label: more than one [$topic] note; rewrite the single complete summary" >&2
      status=1
    fi
    if [[ -n "$topic" ]]; then
      seen_topics="${seen_topics}${topic}
"
    fi
    testflight_lint_extracted_note "$source_label" "$topic" "$note" || status=1
  done < <(printf '%s\n' "$message" | testflight_extract_notes)

  return "$status"
}

# ---------------------------------------------------------------------------
# What to Test format. The whole file is up to three sections, each a heading
# line (New, Fixed or Changed) and "- " bullets, separated by one blank line.
# Nothing comes before the first heading or after the last bullet.
# ---------------------------------------------------------------------------

TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS="${TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS:-4000}"
TESTFLIGHT_SECTIONS="New Fixed Changed"

# Reads one note on stdin. Prints "Section<TAB>bullet" per sentence group.
# A sentence starting with Added, Fixed, or Improved/Moved/Renamed/Removed/
# Combined opens a bullet in New, Fixed, or Changed. Any other sentence is
# appended to the bullet before it. A leading "Added " or "Fixed " is dropped
# when the rest still reads as a phrase; otherwise the word stays.
testflight_note_bullets() {
  awk '
    function is_abbreviation(word,    w) {
      w = tolower(word)
      return (w == "e.g" || w == "i.e" || w == "vs" || w == "etc" || w == "approx" || w == "incl")
    }
    function split_sentences(s,    i, n, len, c, start, word, ws, nc) {
      count = 0
      len = length(s)
      start = 1
      for (i = 1; i <= len; i++) {
        c = substr(s, i, 1)
        if (c != "." && c != "!" && c != "?") continue
        if (i < len) {
          if (substr(s, i + 1, 1) != " ") continue
          nc = substr(s, i + 2, 1)
          while (nc == " " && i + 2 < len) { i++; nc = substr(s, i + 2, 1) }
          if (nc !~ /[A-Z]/) continue
        }
        if (c == "." && i > 1 && substr(s, i - 1, 1) == ".") continue
        ws = i - 1
        while (ws > 0 && substr(s, ws, 1) != " ") ws--
        word = substr(s, ws + 1, i - ws - 1)
        if (c == "." && is_abbreviation(word)) continue
        count++
        sentence[count] = substr(s, start, i - start + 1)
        start = i + 1
        while (substr(s, start, 1) == " ") start++
        i = start - 1
      }
      if (start <= len) {
        count++
        sentence[count] = substr(s, start)
      }
    }
    function section_of(first) {
      if (first == "Added") return "New"
      if (first == "Fixed") return "Fixed"
      if (first == "Improved" || first == "Moved" || first == "Renamed" || first == "Removed" || first == "Combined") return "Changed"
      return ""
    }
    # Dropping the verb must leave a phrase: not when the sentence has a second
    # verb or a clause the heading no longer explains, and not when the first
    # word starts lowercase with a capital inside (iPad, iOS).
    function readable_without_verb(sec, text,    rest, first) {
      rest = text
      sub(/^[A-Za-z]+ +/, "", rest)
      if (rest == "") return 0
      first = rest
      sub(/ .*$/, "", first)
      if (first ~ /^[a-z]+[A-Z]/) return 0
      if (rest ~ / (and|but) (added|fixed|improved|moved|renamed|removed|combined) /) return 0
      if (rest ~ / (so|now) /) return 0
      if (rest ~ /:/) return 0
      if (sec == "Fixed") {
        # "Sync All counting some transfers twice" reads; "Sync All so it …" does not.
        return (rest ~ /^[^,;]* [a-z]+ing /)
      }
      return 1
    }
    function emit(    i) {
      for (i = 1; i <= nb; i++) print bsec[i] "\t" btext[i]
    }
    {
      line = $0
      sub(/^[ \t]+/, "", line)
      sub(/[ \t]+$/, "", line)
      if (line == "") next
      split_sentences(line)
      for (k = 1; k <= count; k++) {
        s = sentence[k]
        first = s
        sub(/[^A-Za-z].*$/, "", first)
        sec = section_of(first)
        if (sec == "") {
          if (nb == 0) { nb = 1; bsec[1] = "Changed"; btext[1] = s }
          else btext[nb] = btext[nb] " " s
          continue
        }
        if (sec != "Changed" && readable_without_verb(sec, s)) {
          sub(/^[A-Za-z]+ +/, "", s)
          s = toupper(substr(s, 1, 1)) substr(s, 2)
        }
        nb++
        bsec[nb] = sec
        btext[nb] = s
      }
    }
    END { emit() }
  '
}

# Reads "Section<TAB>bullet" lines on stdin. Prints the What to Test text:
# New, Fixed, Changed in that order, one blank line between sections, and no
# heading for an empty section. Prints nothing when there are no bullets.
testflight_render_sections() {
  awk '
    {
      tab = index($0, "\t")
      if (tab == 0) next
      sec = substr($0, 1, tab - 1)
      text = substr($0, tab + 1)
      if (text == "") next
      body[sec] = body[sec] "- " text "\n"
    }
    END {
      n = split("New Fixed Changed", order, " ")
      printed = 0
      for (i = 1; i <= n; i++) {
        if (body[order[i]] == "") continue
        if (printed) printf "\n"
        printf "%s\n%s", order[i], body[order[i]]
        printed = 1
      }
    }
  '
}

# Reads a What to Test file as "Section<TAB>bullet" lines (the inverse of
# testflight_render_sections).
testflight_sections_from_file() {
  awk '
    $0 == "New" || $0 == "Fixed" || $0 == "Changed" { sec = $0; next }
    sec != "" && /^- / { print sec "\t" substr($0, 3) }
  ' "$1"
}

testflight_what_to_test_character_count() {
  wc -m < "$1" | tr -d '[:space:]'
}

# Checks a What to Test file against the format. Prints one error per line to
# stderr and returns 1 on any.
testflight_validate_what_to_test() {
  local path="$1"
  local status=0 character_count
  [[ -f "$path" ]] || { echo "error: What to Test file not found: $path" >&2; return 1; }

  awk '
    function fail(msg) { print "error: line " i ": " msg > "/dev/stderr"; bad = 1 }
    {
      lines[NR] = $0
    }
    END {
      if (NR == 0) { print "error: What to Test has no bullets" > "/dev/stderr"; exit 1 }
      rank["New"] = 1; rank["Fixed"] = 2; rank["Changed"] = 3
      last_rank = 0; bullets = 0; pending_heading = 0; prev_blank = 0
      for (i = 1; i <= NR; i++) {
        $0 = lines[i]
        if ($0 in rank) {
          if (i > 1 && !prev_blank) fail("a heading needs a blank line before it")
          if (rank[$0] <= last_rank) fail("headings are New, Fixed, Changed, in that order, each once")
          if (pending_heading) fail("a heading has no bullets")
          last_rank = rank[$0]; pending_heading = 1; prev_blank = 0
        } else if ($0 ~ /^- [^ ]/) {
          if (!last_rank) fail("a bullet comes before the first heading")
          if ($0 ~ /[0-9]+\.[0-9]+\.[0-9]+/ || $0 ~ /\([0-9]+\)/ || tolower($0) ~ /(^|[^a-z])build [0-9]/) {
            fail("a bullet names a version or build number")
          }
          pending_heading = 0; bullets++; prev_blank = 0
        } else if ($0 == "") {
          if (i == 1 || i == NR) fail("blank line at the start or end")
          else if (prev_blank) fail("more than one blank line in a row")
          prev_blank = 1
        } else if ($0 ~ /^-/) {
          fail("a bullet is \"- \" followed by text")
        } else {
          fail("only the headings New, Fixed, Changed and \"- \" bullets are allowed: " $0)
        }
      }
      if (pending_heading) { i = NR; fail("a heading has no bullets") }
      if (bullets == 0) { print "error: What to Test has no bullets" > "/dev/stderr"; bad = 1 }
      exit bad
    }
  ' "$path" || status=1

  character_count="$(testflight_what_to_test_character_count "$path")"
  if [[ "$character_count" -gt "$TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS" ]]; then
    echo "error: What to Test is $character_count characters; App Store Connect allows $TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS" >&2
    status=1
  fi
  return "$status"
}

# Adds one bullet to a What to Test file (created when missing) under a
# section, keeping the canonical order.
testflight_add_bullet() {
  local path="$1" section="$2" text="$3" tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/actualist-what-to-test.XXXXXX")"
  {
    [[ -f "$path" ]] && testflight_sections_from_file "$path"
    printf '%s\t%s\n' "$section" "$text"
  } | testflight_render_sections > "$tmp"
  mv "$tmp" "$path"
}

# Reads a range of commits and prints the draft What to Test text from the
# newest note per topic. Notes that are not tagged public summaries are
# skipped with a warning. Stops at $1 notes (default 80) and skips a note
# that would push the text past the App Store Connect limit.
testflight_generate_draft() {
  local range="$1"
  local limit="${2:-80}"
  local tmp_dir seen_topics accepted=0 line topic note pairs candidate
  tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/actualist-what-to-test-draft.XXXXXX")"
  seen_topics="$tmp_dir/topics"
  pairs="$tmp_dir/pairs"
  candidate="$tmp_dir/candidate"
  : > "$seen_topics"
  : > "$pairs"

  while IFS= read -r line; do
    testflight_split_note_line "$line"
    topic="$_tf_topic"
    note="$_tf_note"
    [[ -n "$note" ]] || continue
    if ! testflight_note_is_publishable "$topic" "$note"; then
      echo "warning: skipping TestFlight-Note that is not a tagged public summary: $note" >&2
      continue
    fi
    grep -Fxq -- "$topic" "$seen_topics" && continue
    [[ "$accepted" -lt "$limit" ]] || break
    cp "$pairs" "$candidate"
    printf '%s\n' "$note" | testflight_note_bullets >> "$candidate"
    if [[ "$(testflight_render_sections < "$candidate" | wc -m | tr -d '[:space:]')" -le "$TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS" ]]; then
      mv "$candidate" "$pairs"
      printf '%s\n' "$topic" >> "$seen_topics"
      accepted=$((accepted + 1))
    else
      echo "warning: skipping [$topic]; the text would exceed $TESTFLIGHT_WHAT_TO_TEST_MAX_CHARS characters" >&2
    fi
  done < <(testflight_note_lines "$range")

  testflight_render_sections < "$pairs"
  rm -rf "$tmp_dir"
}
