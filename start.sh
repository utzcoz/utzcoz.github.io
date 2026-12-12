#!/bin/bash

bundle config set --local path 'vendor/bundle' &&
(bundle check >/dev/null 2>&1 || bundle install) &&
bundle exec jekyll serve --watch --trace
