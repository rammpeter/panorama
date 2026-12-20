# syntax=docker/dockerfile:1.7
# Build application Panorama for Oracle
# Peter Ramm, 28.12.2016

# Usage:
# Build image:                    > docker build --build-arg JRUBY_VERSION=$JRUBY_VERSION -t rammpeter/panorama .
# Build with buildx:              > docker buildx build --progress=plain --build-arg JRUBY_VERSION=10.1.0.0 -t rammpeter/panorama --load .
# Create container from image:    > docker run --name panorama -p 8080:8080 -d rammpeter/panorama

# create container with tnsnames.ora from host and timezone set
# > docker run --name panorama -p 8080:8080 -v $TNS_ADMIN/tnsnames.ora:/etc/tnsnames.ora -e TNS_ADMIN=/etc -e TZ="Europe/Berlin" -d rammpeter/panorama:latest

# STAGE 1: App build and creation of a stripped Java runtime with jlink, based on the full JDK
FROM docker.io/eclipse-temurin:27 AS build_stage

# Java modules needed by JRuby, Rails, jruby-openssl and the Oracle JDBC driver, extend this list if a module is missing at runtime
# jdk.jcmd is not needed at runtime but allows diagnostics with jcmd, jstack etc. inside the container
# all modules = java.base,java.desktop,java.instrument,java.logging,java.management,java.management.rmi,java.naming,java.net.http,java.prefs,java.rmi,java.scripting,java.security.jgss,java.security.sasl,java.sql,java.sql.rowset,java.transaction.xa,java.xml,java.xml.crypto,jdk.charsets,jdk.crypto.cryptoki,jdk.localedata,jdk.jfr,jdk.management,jdk.management.jfr,jdk.naming.dns,jdk.net,jdk.security.auth,jdk.security.jgss,jdk.unsupported,jdk.zipfs,jdk.jcmd
# Modules removed from list: java.desktop
ARG JAVA_MODULES=java.base,java.instrument,java.logging,java.management,java.management.rmi,java.naming,java.net.http,java.prefs,java.rmi,java.scripting,java.security.jgss,java.security.sasl,java.sql,java.sql.rowset,java.transaction.xa,java.xml,java.xml.crypto,jdk.charsets,jdk.crypto.cryptoki,jdk.localedata,jdk.jfr,jdk.management,jdk.management.jfr,jdk.naming.dns,jdk.net,jdk.security.auth,jdk.security.jgss,jdk.unsupported,jdk.zipfs,jdk.jcmd

RUN  echo "### create stripped Java runtime with jlink" && \
     jlink --add-modules $JAVA_MODULES \
           --strip-debug \
           --no-man-pages \
           --no-header-files \
           --compress=zip-6 \
           --output /opt/java/jre && \
     /opt/java/jre/bin/java --list-modules && \
     du -sh /opt/java/jre

ENV BACKEND_SRC_PATH=.
ARG JRUBY_VERSION
ENV JRUBY_HOME=/opt/jruby-$JRUBY_VERSION
ENV PATH "$JRUBY_HOME/bin:$PATH"
ENV RAILS_ENV=production

WORKDIR /opt/panorama

COPY ${BACKEND_SRC_PATH} .

# Not nneded because done again st last stage
# RUN  microdnf update
# RUN  microdnf install wget tar gzip curl bash tzdata git
# use essential instead of "make gcc" to install also the needed libs and headers

RUN apt-get update && apt-get install -y \
        wget ca-certificates tar gzip curl bash tzdata git build-essential nodejs && \
    rm -rf /var/lib/apt/lists/*
# RUN  microdnf install wget tar gzip curl bash tzdata make clang git
RUN  echo "### install jruby" && \
     (cd /opt && wget https://repo1.maven.org/maven2/org/jruby/jruby-dist/$JRUBY_VERSION/jruby-dist-$JRUBY_VERSION-bin.tar.gz) && \
     (cd /opt && tar -xvf jruby-dist-$JRUBY_VERSION-bin.tar.gz && rm jruby-dist-$JRUBY_VERSION-bin.tar.gz) && \
     ruby -v
RUN  date # show  timezone
RUN  echo '### due to error building digest-crc:6.0.3 sh: line 0: exec: jrake: not found' && \
     ln -s /opt/jruby-$JRUBY_VERSION/bin/rake /opt/jruby-$JRUBY_VERSION/bin/jrake

RUN  echo "### update installed system gems" && \
     gem update --system --no-doc

RUN  echo "gem: --no-rdoc --no-ri" > ~/.gemrc
RUN  gem install bundler
# terser is part of development/test group, but needed for assets:precompile
RUN  bundle config set deployment 'true'
RUN  bundle config install.args "--no-document"
RUN  rm -rf vendor/bundle # remove old vendor gems
# Ensure bundle install uses the correct JRE
RUN  bundle lock --add-platform universal-java-21 && \
     bundle lock --add-platform universal-java-24

RUN  bundle config set --local without 'development test'
# RUN  bundle install --jobs 4 --no-cache
RUN  bundle install --no-cache

RUN  bundle exec rake assets:precompile

RUN  rm -rf $HOME/.bundle/cache    && \
     rm -rf $JRUBY_HOME/share/ri/* && \
     rm -f *.war                   && \
     rm -f Panorama.log            && \
     rm -f Usage.log               && \
     rm -rf lib/ojdbc11.jar        && \
     rm -rf log/*                  && \
     rm -rf tmp/*                  && \
     rm -rf test/*                 && \
     rm -f vendor/cache/*          && \
     rm -rf vendor/bundle/jruby/*/cache/* && \
     rm -rf wiki

# Remove the directories of the gems listed in excluded_gems.txt, like the jarbler build does for Panorama.jar
# Same parsing as in Gemfile and config/jarble.rb: lines are "name" or "name, version", empty lines and comments are ignored
# The gemspecs remain, so Bundler still finds all gems of Gemfile.lock, the gems are declared "require: false" in Gemfile
RUN  echo "### remove gems listed in excluded_gems.txt" && \
     grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' excluded_gems.txt | cut -d, -f1 | sed 's/[[:space:]]//g' | \
     while read -r name; do \
       for dir in vendor/bundle/jruby/*/gems/${name}-[0-9]*; do \
         if [ -d "$dir" ]; then echo "removing $dir"; rm -rf "$dir"; fi; \
       done; \
     done

# STAGE 2: Runtime image based on minimal Ubuntu (same release as the temurin JDK image) with the jlink-ed Java runtime
FROM docker.io/ubuntu:26.04 AS runtime_stage

ARG JRUBY_VERSION
# UID and GID of the user panorama that runs the application, UID 1000 is already used by user ubuntu in the base image
ARG PANORAMA_UID=10001
ARG PANORAMA_GID=10001
ENV JAVA_HOME=/opt/java/openjdk \
    JRUBY_HOME=/opt/jruby-$JRUBY_VERSION \
    WORKDIR=/opt/panorama \
    PANORAMA_VAR_HOME=/var/opt/panorama \
    LANG=C.UTF-8
ENV PATH=$JRUBY_HOME/bin:$JAVA_HOME/bin:$PATH

# tzdata allows setting the timezone with "docker run -e TZ=...", ca-certificates for TLS connections
RUN apt-get update && apt-get upgrade -y && \
    apt-get install -y --no-install-recommends \
        curl bash netbase tzdata ca-certificates && \
    apt-get autoclean && \
    rm -rf /var/lib/apt/lists/*

COPY --from=build_stage /opt/java/jre $JAVA_HOME
RUN  java -version

# Remove malicious Pebble binary that was installed by the base image
RUN rm -rf /usr/bin/pebble

# setpriv (util-linux) is used by run_Panorama_docker.sh to switch from root to user panorama
RUN groupadd --gid $PANORAMA_GID panorama && \
    useradd  --uid $PANORAMA_UID --gid $PANORAMA_GID --no-create-home --home-dir $WORKDIR --shell /usr/sbin/nologin panorama && \
    command -v setpriv

WORKDIR $WORKDIR

COPY --from=build_stage $JRUBY_HOME $JRUBY_HOME
COPY --from=build_stage $WORKDIR    $WORKDIR

# The application stays owned by root and read-only for user panorama, only these directories are writable
# Group 0 with group permissions = user permissions allows also running with an arbitrary UID (e.g. OpenShift)
RUN mkdir -p $WORKDIR/tmp $WORKDIR/log $PANORAMA_VAR_HOME && \
    chown -R panorama:0 $WORKDIR/tmp $WORKDIR/log $PANORAMA_VAR_HOME && \
    chmod -R g=u        $WORKDIR/tmp $WORKDIR/log $PANORAMA_VAR_HOME

# STAGE 3: Image from scratch with the file system of stage 2 in one single layer, without the layer history of the base image
# The metadata (ENV, WORKDIR, VOLUME, CMD etc.) is not inherited from stage 2 and must be declared again here
FROM scratch
LABEL org.opencontainers.image.authors="Peter Ramm <peter@ramm-oberhermsdorf.de>"

ARG JRUBY_VERSION
ENV JAVA_HOME=/opt/java/openjdk \
    JRUBY_HOME=/opt/jruby-$JRUBY_VERSION \
    WORKDIR=/opt/panorama \
    PANORAMA_VAR_HOME=/var/opt/panorama \
    LANG=C.UTF-8
ENV PATH=$JRUBY_HOME/bin:$JAVA_HOME/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

COPY --from=runtime_stage / /

WORKDIR $WORKDIR

VOLUME $PANORAMA_VAR_HOME

EXPOSE 8080/tcp

# The container starts as root to correct the ownership of PANORAMA_VAR_HOME (e.g. host volumes of previous releases),
# then run_Panorama_docker.sh switches to user panorama. With "docker run --user ..." it runs directly as the given user.
# use bracket syntax to ensure it runs with PID 1 and receives SIGTERM signal
CMD     ["/opt/panorama/run_Panorama_docker.sh"]

HEALTHCHECK --interval=5m --timeout=3s CMD curl localhost:8080 2>/dev/null | grep "Please choose saved connection " >/dev/null || exit 1
