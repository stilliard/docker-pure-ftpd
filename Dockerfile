ARG DEBIAN_VERSION=trixie

# Stage 1: builder debian image
FROM debian:${DEBIAN_VERSION} as builder

# install package building helpers
# rsyslog for logging (ref https://github.com/stilliard/docker-pure-ftpd/issues/17)
# Enable deb-src repos needed for apt-get source & build-dep:
#   Trixie+ uses DEB822 format (.sources files); older distros use traditional sources.list
ENV DEBIAN_FRONTEND noninteractive
# Retry transient mirror/CDN fetch failures (e.g. connection resets) instead
# of failing the whole build on a single flaky download.
RUN echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-retries
RUN if [ -f /etc/apt/sources.list.d/debian.sources ]; then \
		sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources; \
	else \
		sed -i '/^deb /p;s/^deb /deb-src /' /etc/apt/sources.list; \
	fi && \
	apt-get -y update && \
	apt-get -y --fix-missing install dpkg-dev debhelper &&\
	apt-get -y build-dep pure-ftpd


# Build upstream's release using Debian's packaging, as Debian is still on 1.0.50
# To upgrade, change the version & the sha256 of the .tar.gz (listed on the GitHub release)
ARG PURE_FTPD_VERSION=1.0.55
ARG PURE_FTPD_SHA256=a732d80ffd43826b39e6fee347ce3effc03f4add59a574a7eebd12dc520aaa27
ADD https://github.com/jedisct1/pure-ftpd/releases/download/${PURE_FTPD_VERSION}/pure-ftpd-${PURE_FTPD_VERSION}.tar.gz /tmp/pure-ftpd/upstream.tar.gz

# Debian's patches are dropped as they're for 1.0.50 and not needed here
# We also need to remove the need for CAP_SYS_NICE and CAP_DAC_READ_SEARCH
RUN cd /tmp/pure-ftpd/ && \
	echo "${PURE_FTPD_SHA256}  upstream.tar.gz" | sha256sum -c - && \
	apt-get source pure-ftpd && \
	mkdir build && \
	tar -xzf upstream.tar.gz -C build --strip-components=1 && \
	cp -a pure-ftpd-*/debian build/ && \
	cd build && \
	rm -r debian/patches && \
	sed -i "1s/(.*)/(${PURE_FTPD_VERSION}-1)/" debian/changelog && \
	sed -i '/CAP_SYS_NICE,/d; /CAP_DAC_READ_SEARCH/d; s/CAP_SYS_CHROOT,/CAP_SYS_CHROOT/;' src/caps_p.h && \
	dpkg-buildpackage -b -uc


# Stage 2: actual pure-ftpd image
FROM debian:${DEBIAN_VERSION}-slim

# feel free to change this ;)
LABEL maintainer "Andrew Stilliard <andrew.stilliard@gmail.com>"

# install dependencies
# FIXME : libcap2 is not a dependency anymore. .deb could be fixed to avoid asking this dependency
ENV DEBIAN_FRONTEND noninteractive
ARG SSL_LIB=libssl3
RUN echo 'Acquire::Retries "5";' > /etc/apt/apt.conf.d/80-retries
RUN apt-get -y update && \
	apt-get  --no-install-recommends --yes install \
	libc6 \
	libcap2 \
    libmariadb3 \
	libpam0g \
	${SSL_LIB} \
	libsodium23 \
    openbsd-inetd \
    openssl \
    perl \
	rsyslog

COPY --from=builder /tmp/pure-ftpd/*.deb /tmp/pure-ftpd/

# install the new deb files
RUN dpkg -i /tmp/pure-ftpd/pure-ftpd-common*.deb &&\
	dpkg -i /tmp/pure-ftpd/pure-ftpd_*.deb && \
	# dpkg -i /tmp/pure-ftpd/pure-ftpd-ldap_*.deb && \
	# dpkg -i /tmp/pure-ftpd/pure-ftpd-mysql_*.deb && \
	# dpkg -i /tmp/pure-ftpd/pure-ftpd-postgresql_*.deb && \
	rm -Rf /tmp/pure-ftpd

# prevent pure-ftpd upgrading
RUN apt-mark hold pure-ftpd pure-ftpd-common

# setup ftpgroup and ftpuser
RUN groupadd ftpgroup &&\
	useradd -g ftpgroup -d /home/ftpusers -s /dev/null ftpuser

# configure rsyslog logging
RUN echo "" >> /etc/rsyslog.conf && \
	echo "#PureFTP Custom Logging" >> /etc/rsyslog.conf && \
	echo "ftp.* /var/log/pure-ftpd/pureftpd.log" >> /etc/rsyslog.conf && \
	echo "Updated /etc/rsyslog.conf with /var/log/pure-ftpd/pureftpd.log"

# setup run/init file
COPY run.sh /run.sh
RUN chmod u+x /run.sh

# cleaning up
RUN apt-get -y clean \
	&& apt-get -y autoclean \
	&& apt-get -y autoremove \
	&& rm -rf /var/lib/apt/lists/*

# default publichost, you'll need to set this for passive support
ENV PUBLICHOST localhost

# couple available volumes you may want to use
VOLUME ["/home/ftpusers", "/etc/pure-ftpd/passwd"]

# startup
CMD /run.sh -l puredb:/etc/pure-ftpd/pureftpd.pdb -E -j -R -P $PUBLICHOST

EXPOSE 21 30000-30009
