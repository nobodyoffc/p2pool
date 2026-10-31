FROM python:2.7.18-slim-stretch

# Debian Stretch has moved to the archive. A fresh build needs that mirror
# before pip can install Twisted.
RUN set -eux; \
    if [ -f /etc/apt/sources.list ]; then \
      sed -i 's|http://deb.debian.org/debian|http://archive.debian.org/debian|g; s|http://security.debian.org/debian-security|http://archive.debian.org/debian-security|g; s|http://security.debian.org/|http://archive.debian.org/|g' /etc/apt/sources.list; \
      sed -i '/stretch-updates/d' /etc/apt/sources.list; \
      printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99no-check-valid; \
    fi

# If you need a pip mirror, uncomment the next line.
# RUN pip config set global.index-url https://mirrors.ustc.edu.cn/pypi/web/simple
RUN pip install --no-cache-dir 'Twisted==20.3.0'
