#!/bin/sh
# Whether a commit subject is a Conventional Commit: a type, an optional scope in
# parentheses, an optional ! for a breaking change, a colon and a space, then what is true
# once the change lands. For example: "fix(panel): the bars fit a long mod name".
#
# Two types carry meaning, as the specification gives them: feat, a new minor version, and
# fix, a new patch. Any other type is a label, so no list of types is kept here: keeping one
# would restate the specification's default and refuse a word it allows. ! marks a breaking
# change on any type.
#
# One check, run in three places: on a pull request's title, which becomes the squashed
# commit; on what lands on main after a merge; and, by the commit-msg hook, on each commit
# message before it is made.
#
#   sh .github/conventional-commit.sh "<subject>"
set -eu

subject=${1-}
if printf '%s\n' "$subject" | grep -Eq '^[A-Za-z]+(\([^()]+\))?!?: [^ ]'; then
    exit 0
fi

printf '%s\n' "Not a Conventional Commit: \"$subject\"." \
    "Write <type>[(scope)][!]: <what is true once it lands>. feat and fix carry meaning;" \
    "any other type, such as docs, build or test, is a label." >&2
exit 1
