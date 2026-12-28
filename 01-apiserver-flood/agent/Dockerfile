FROM golang:1.27-alpine AS build
WORKDIR /src
COPY go.mod main.go ./
RUN CGO_ENABLED=0 go build -trimpath -o /telemetry-agent .

FROM scratch
COPY --from=build /telemetry-agent /telemetry-agent
USER 65534
ENTRYPOINT ["/telemetry-agent"]
