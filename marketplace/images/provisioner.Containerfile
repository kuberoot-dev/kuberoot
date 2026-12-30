# The context holds a static kuberoot-provisioner for each architecture.
FROM scratch
ARG TARGETARCH
COPY kuberoot-provisioner-${TARGETARCH} /kuberoot-provisioner
USER 65532:65532
ENTRYPOINT ["/kuberoot-provisioner"]
