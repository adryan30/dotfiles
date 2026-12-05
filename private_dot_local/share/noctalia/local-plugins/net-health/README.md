# Network Health (`potato/net-health`)

Local Noctalia plugin that monitors LAN vs WAN packet loss, isolates which hop
packet loss starts on (router vs ISP backbone), tracks DNS UDP failure rates and
TCP retransmissions, and runs on-demand IPv6 + website timing checks.

- **Bar widget (`potato/net-health:health`)**: lightweight background probe every
  20s (gateway + external IPv4 ping burst + UDP DNS check + TCP retransmit delta).
  Right-click triggers an immediate re-test; left-click opens the diagnostic panel.
- **Panel (`potato/net-health:panel`)**: on-demand full trace with hop-by-hop
  packet loss, IPv4 vs IPv6 targets, website timings, and one-click plain-text
  report copy for ISP support.
