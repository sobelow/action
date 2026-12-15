FROM elixir:1.18.3 AS review
WORKDIR /scanner
ENV MIX_ENV=prod
# The review consumer and scanner must come from the same trusted revision.
RUN git init -q && \
    git fetch --depth=1 https://github.com/sobelow/sobelow.git 2994eb24743aafd7fcc5382584fc4f9392b30507 && \
    git checkout --detach FETCH_HEAD && \
    mix local.hex --force && mix deps.get --only prod && mix compile

FROM elixir:1.18.3
COPY --from=review /scanner/_build/prod/lib /opt/sobelow/lib
COPY --from=review /scanner/bench/review_inputs.exs /scanner/bench/review_summary.exs /opt/sobelow/
COPY review.exs /opt/sobelow/
COPY sobelow.sh /sobelow.sh
ENTRYPOINT ["/sobelow.sh"]
