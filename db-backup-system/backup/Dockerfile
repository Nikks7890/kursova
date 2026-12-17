FROM postgres:16-alpine

RUN apk add --no-cache bash gzip tzdata gnupg rclone ca-certificates

COPY scripts/ /scripts/
COPY crontab /etc/crontabs/root
COPY .gpg-passphrase /scripts/.gpg-passphrase

RUN chmod +x /scripts/*.sh
RUN chmod 600 /scripts/.gpg-passphrase

CMD ["crond", "-f", "-l", "2"]