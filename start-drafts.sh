#!/bin/bash

# We should run follow commented command to fix ffi compatibility problem on M1.
# gem install --user-install ffi -- --enable-libffi-alloc
bundle config set --local path 'vendor/bundle' &&
(bundle check >/dev/null 2>&1 || bundle install) &&
bundle exec jekyll serve --watch --trace --drafts
