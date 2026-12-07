.PHONY: docker-image

# Optional: run any make target in a container that holds the host tools
# (docker/Dockerfile), e.g. "make docker-iso" or "make docker-stage2". The
# tree is mounted at the same path, so native and container runs can take
# turns on one tree. Variables given on the command line are passed on.
#
# The chroot steps mount /dev, /proc, /sys and tmpfs, which needs
# CAP_SYS_ADMIN and Docker's AppArmor and seccomp profiles turned off. This
# is not a security boundary: root in the container is close to root on
# the host. The cloud image needs loop devices with partitions as well, so
# "docker-cloudimage" runs privileged with the host's /dev.
DOCKER ?= docker
DOCKER_IMAGE ?= lunar-iso-build
DOCKER_RUN_OPTS ?=
DOCKER_CAPS = --cap-add SYS_ADMIN --security-opt apparmor=unconfined \
	--security-opt seccomp=unconfined
DOCKER_CAPS_cloudimage = --privileged -v /dev:/dev

docker-image:
	$(DOCKER) build -t $(DOCKER_IMAGE) $(ISO_SOURCE)/docker

# --init: make doesn't handle signals as PID 1, so Ctrl-C would not stop it
docker-%: docker-image
	@tty=; [ -t 0 ] && tty=-it; \
	$(DOCKER) run --rm --init $$tty $(or $(DOCKER_CAPS_$*),$(DOCKER_CAPS)) \
	  -v $(ISO_SOURCE):$(ISO_SOURCE) -w $(ISO_SOURCE) $(DOCKER_RUN_OPTS) \
	  $(DOCKER_IMAGE) make $* $(MAKEOVERRIDES)
