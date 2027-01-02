# Isolate the Hermes gateway and vLLM on an internal network

The Hermes gateway runs commands chosen by a model, and a web page or file can inject instructions into that model. We therefore treat every command the agent runs as potentially hostile. Hermes describes its own command approvals and secret filtering as not being containment, so the network has to provide it. The people who sign in and the pinned images are trusted.

The gateway and every Service run only on internal Docker networks with no route to the host, the LAN or the internet. Small containers connect them to the outside:

- A **relay** (HAProxy, plain TCP) publishes vLLM on `127.0.0.1:8000`. Clients on the host, such as pi, keep using `localhost:8000`. A second one publishes the gateway on port 9120, so that this port is open only while the gateway is on.
- A **proxy** (Squid) is the gateway's only way out. It allows HTTPS to the domains on the Allowlist, which starts empty, and refuses private addresses. It looks up a domain only after finding it on the Allowlist, because the lookup itself could carry data out. It shares a network with the gateway but not with vLLM, which would otherwise have the same access.

Prometheus and Grafana are not on the gateway's network, so the agent can't reach them. Prometheus reads vLLM's metrics over a second internal network. Both are published on `127.0.0.1` only, from an ordinary bridge network of their own.

The internal networks use Docker's `isolated` gateway mode. An internal network without it still gives containers an address of the host, and with it every host service that listens on all interfaces.

## Considered options

- Host networking, as first planned. The agent could reach every service on the host's localhost.
- An ordinary bridge network. It protects localhost, but SSH and remote desktop stay reachable through the host's LAN address, and the internet stays open.
- Publish vLLM directly on `127.0.0.1:8000`, without a relay. This needs a second, non-internal network, which gives vLLM and the model code it loads internet access.
- No outbound access at all. It is the strongest choice, but rules out web search and other providers for good.
- Tinyproxy or Envoy instead of Squid. Tinyproxy has weaker rules, and Envoy needs much more configuration.
- Put Prometheus and Grafana behind the relay too. The relay is on the gateway's network, so the agent could reach them through it.

## Consequences

- The relay runs with every Service, also for users without Hermes.
- Docker Engine 28 or later is required for the `isolated` mode.
- vLLM can't fetch images that a request names by URL.
- vLLM, Prometheus and Grafana are no longer reachable from the LAN. Other machines need an SSH tunnel.
- Web search and other providers work in Hermes only after their domains are added to the Allowlist.
- The proxy sees domains, not content. An allowed domain that accepts uploads can still be used to send data out. It also checks only the domain the tunnel is opened to, so an allowed domain on a shared CDN opens other sites on that CDN (#84).
- The gateway sees all sign-ins as coming from the relay, so they share one login rate limit.
- Prometheus and Grafana keep internet access. They hold no secrets of this setup.
- pi runs directly on the host as the user. This decision doesn't protect against it.
