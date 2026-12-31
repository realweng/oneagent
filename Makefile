BINARY := oneagent
LDFLAGS := -s -w -X oneagent/internal/cli.Version=0.1.0-dev
GOFLAGS := -trimpath

.PHONY: proto build-darwin build-windows build-linux build-all ui-build macos-test macos-bundle test test-race vet size-check clean

proto:
	@mkdir -p internal/proto/v1
	@PATH="$$(go env GOPATH)/bin:$$PATH" protoc \
		-I protocol/proto \
		--go_out=. \
		--go_opt=module=oneagent \
		protocol/proto/oneagent/v1/*.proto

build-darwin:
	@mkdir -p bin/darwin
	CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/darwin/$(BINARY) ./cmd/oneagent

build-windows:
	@mkdir -p bin/windows
	CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/windows/$(BINARY).exe ./cmd/oneagent

build-linux:
	@mkdir -p bin/linux
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build $(GOFLAGS) -ldflags="$(LDFLAGS)" -o bin/linux/$(BINARY) ./cmd/oneagent

build-all: build-darwin build-windows build-linux

size-check: build-all
	@ls -lh bin/darwin/$(BINARY) bin/windows/$(BINARY).exe bin/linux/$(BINARY)

ui-build:
	npm --prefix webview-ui ci
	npm --prefix webview-ui run typecheck
	npm --prefix webview-ui run check:i18n
	npm --prefix webview-ui run build
	npm --prefix webview-ui run check:csp

macos-test:
	swift test --package-path clients/macos

macos-bundle: build-darwin ui-build
	bash clients/macos/scripts/bundle_app.sh

vet:
	go vet ./...

test:
	go test ./...

test-race:
	go test -race -coverprofile=coverage.out ./internal/... ./cmd/...

clean:
	rm -rf bin coverage.out
