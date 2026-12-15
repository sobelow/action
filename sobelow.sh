#!/bin/sh
set -eu

flags=${1:-}
report=${2:-true}
review=${3:-false}
baseline=${4:-}

if [ "$review" = true ]; then
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cd "$work"
    # Only publish the consumer's Markdown and the selected workflow commands.
    # A compiler warning or exception could include private source or review text.
    if ! elixir -pa '/opt/sobelow/lib/*/ebin' /opt/sobelow/review.exs \
        "$flags" "$report" "$baseline" > /dev/null 2>&1; then
        echo 'Sobelow could not run the review. Check the workflow and checkout.' >&2
        exit 2
    fi
    cat summary.md >> "$GITHUB_STEP_SUMMARY"
    cat annotations
    exit "$(cat status)"
fi

if [ "$review" != false ] || [ -n "$baseline" ]; then
    echo 'Use review: true to compare a pull request with a baseline.' >&2
    exit 2
fi

# Install outside the checkout so Mix never loads the target project's mix.exs.
(cd /tmp && mix local.hex --force && mix escript.install hex sobelow --force)

# Preserve the existing space-separated CLI flags without expanding wildcards.
set -f
# shellcheck disable=SC2086
set -- $flags
if [ "$report" = false ]; then
    exec "$HOME/.mix/escripts/sobelow" "$@"
else
    exec "$HOME/.mix/escripts/sobelow" "$@" --format sarif >> results.sarif
fi
