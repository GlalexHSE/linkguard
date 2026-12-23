FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends apache2 libapache2-mod-security2 \
 && a2enmod ssl proxy proxy_http headers rewrite status \
 && a2dissite 000-default \
 && rm -rf /var/lib/apt/lists/*
COPY site.conf /etc/apache2/sites-enabled/linkguard.conf
CMD ["apachectl", "-D", "FOREGROUND"]
