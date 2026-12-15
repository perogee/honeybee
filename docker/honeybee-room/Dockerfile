# This Dockerfile assumes that it is being built from the project root directory, e.g.:
# $ docker build -f docker/honeybee-room/Dockerfile -t honeybee-room .

# --- Builder ----------------
FROM opensauce04/honeybee-build-environment:latest AS builder

RUN mkdir /var/honeybee-src/
COPY ./ /var/honeybee-src/

RUN mkdir ./builddir/
WORKDIR ./builddir/
RUN cmake /var/honeybee-src -G Ninja \
                          -DENABLE_QT=OFF \
                          -DENABLE_GDBSTUB=OFF \
                          -DENABLE_TESTS=OFF \
                          -DENABLE_ROOM=ON \
                          -DENABLE_ROOM_STANDALONE=ON
RUN ninja
RUN mv ./bin/Release/honeybee-room /usr/local/bin/

# --- Final ------------------
FROM debian:trixie AS final

RUN apt-get update && apt-get -y full-upgrade
RUN apt-get install -y iputils-ping net-tools

COPY --from=builder /usr/local/bin/honeybee-room /usr/local/bin/honeybee-room
