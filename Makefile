BINARY := oneagent
VERSION ?= 0.1.0-dev
LDFLAGS := -s -w -X oneagent/internal/cli.Version=$(VERSION)
GOFLAGS := -trimpath
HOST_ARCH := $(shell uname -m)

ifeq ($(HOST_ARCH),x86_64)
HOST_GOARCH := amd64
else ifeq ($(HOST_ARCH),arm64)
HOST_GOARCH := arm64
else ifeq ($(HOST_ARCH),aarch64)
HOST_GOARCH := arm64
else
HOST_GOARCH := $(HOST_ARCH)
endif

DARWIN_ARCH ?= $(HOST_ARCH)
ifeq ($(DARWIN_ARCH),x86_64)
DARWIN_GOARCH := amd64
else ifeq ($(DARWIN_ARCH),arm64)
DARWIN_GOARCH := arm64
else
DARWIN_GOARCH := $(DARWIN_ARCH)
endif

.PHONY: proto build-darwin build-darwin-arm64 build-darwin-x64 build-windows build-windows-x64 build-windows-arm64 build-linux build-linux-amd64 build-linux-arm64 build-all macos-test macos-bundle test test-race vet size-check clean

proto:
	@mkdir -p internal/proto/v1
	@PATH="$$(go env GOPATH)/bin:$$PATH" protoc \
		-I protocol/proto \
		--go_out=. \
		--go_opt=module=oneagent \
		protocol/proto/oneagent/v1/*.proto

build-darwin:
	@mkdir -p bin/darwin/$(DARWIN_GOARCH)
	CGO_ENABLED=0 GOOS=darwin GOARCH=$(DARWIN_GOARCH) go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/darwin/$(DARWIN_GOARCH)/$(BINARY) ./cmd/oneagent

build-darwin-arm64:
	@$(MAKE) build-darwin DARWIN_ARCH=arm64

build-darwin-x64:
	@$(MAKE) build-darwin DARWIN_ARCH=x86_64

build-windows:
	@mkdir -p bin/windows
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/windows/$(BINARY).exe ./cmd/oneagent

build-windows-x64: build-windows

build-windows-arm64:
	@mkdir -p bin/windows/arm64
	CGO_ENABLED=0 GOOS=windows GOARCH=arm64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/windows/arm64/$(BINARY).exe ./cmd/oneagent

build-linux:
	@mkdir -p bin/linux
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/linux/$(BINARY) ./cmd/oneagent

build-linux-amd64: build-linux

build-linux-arm64:
	@mkdir -p bin/linux/arm64
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/linux/arm64/$(BINARY) ./cmd/oneagent

build-all: build-darwin build-windows build-linux

size-check: build-all
	@ls -lh bin/darwin/$(DARWIN_GOARCH)/$(BINARY) bin/windows/$(BINARY).exe bin/linux/$(BINARY)

macos-test:
	swift test --package-path clients/macos

macos-bundle: build-darwin
	bash clients/macos/scripts/bundle_app.sh --arch $(DARWIN_ARCH)

vet:
	go vet ./...

test:
	go test ./...

test-race:
	go test -race -coverprofile=coverage.out ./internal/... ./cmd/...

clean:
	rm -rf bin coverage.out
