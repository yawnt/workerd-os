using Workerd = import "/workerd/workerd.capnp";

const config :Workerd.Config = (
  services = [
    (name = "main", worker = .mainWorker),
    (name = "internet", network = (
      allow = ["public"],
      tlsOptions = (trustBrowserCas = true),
    )),
    (name = "do-storage", disk = (path = "/var/lib/workerd", writable = true, allowDotfiles = true)),
    (name = "creds", disk = (path = "/run/credentials/workerd.service", writable = false)),
  ],
  sockets = [
    (name = "http", address = "0.0.0.0:80", http = (), service = "main"),
    (name = "http-alt", address = "0.0.0.0:8080", http = (), service = "main"),
  ],
);

const mainWorker :Workerd.Worker = (
  modules = [
    (name = "demo.mjs", esModule = embed "demo.mjs"),
  ],
  compatibilityDate = "2026-01-01",
  globalOutbound = "internet",
  durableObjectNamespaces = [
    (className = "Counter", uniqueKey = "workerd-os-demo-counter-v1", enableSql = true),
  ],
  durableObjectStorage = (localDisk = "do-storage"),
  bindings = [
    (name = "COUNTER", durableObjectNamespace = "Counter"),
    (name = "CREDS", service = "creds"),
  ],
);
