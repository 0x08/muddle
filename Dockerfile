# The official image for Ruby 4.1.0 isn't out yet. Once it is, change the
# default here (or build with --build-arg RUBY_VERSION=4.1.0).
ARG RUBY_VERSION=4.0.10
FROM ruby:${RUBY_VERSION}-slim-trixie AS base
WORKDIR /app
ENV BUNDLE_DEPLOYMENT=1 \
    BUNDLE_WITHOUT=development:test \
    BUNDLE_PATH=/usr/local/bundle \
    BUNDLE_VERSION=system

FROM base AS build
RUN apt-get update \
    && apt-get install -y --no-install-recommends build-essential libssl-dev \
    && rm -rf /var/lib/apt/lists/*
COPY Gemfile Gemfile.lock ./
RUN bundle install --jobs 4 && rm -rf /usr/local/bundle/cache /usr/local/bundle/ruby/*/cache

FROM base
COPY --from=build /usr/local/bundle /usr/local/bundle
COPY Gemfile Gemfile.lock ./
COPY bin ./bin
COPY lib ./lib
COPY public ./public
# Mount another world over this file to play that instead.
COPY config/muddle.yaml /etc/muddle/muddle.yaml
# The saved world; mount a volume here to keep it.
RUN install -d -o 10001 -g 10001 -m 700 /data
ENV MUDDLE_STATE=/data/state.yaml
VOLUME /data
USER 10001:10001
EXPOSE 8080
CMD ["bin/muddle"]
