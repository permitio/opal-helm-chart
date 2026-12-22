#!/bin/sh
set -eu

cd /opt/e2e/policy-repo-working
sed -i 's/users/losers/g' data.json
git commit -am 'test: replace the users data set'
git push
