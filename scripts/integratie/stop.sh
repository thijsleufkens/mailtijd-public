#!/usr/bin/env bash
docker rm -f mailtijd-dovecot mailtijd-radicale >/dev/null 2>&1 || true
docker network rm mailtijd-test >/dev/null 2>&1 || true
