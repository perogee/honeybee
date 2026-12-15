#!/bin/bash -ex

# This script assumes that Docker is installed

docker run -it --rm -v $(pwd):/mnt opensauce04/honeybee-build-environment:$(uname -m)
