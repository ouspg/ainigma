export interface ConnectionExample {
  readonly label: string;
  readonly command: string;
  readonly note: string;
}

function shellQuote(value: string): string {
  return `'${value.replaceAll("'", `'"'"'`)}'`;
}

function authority(host: string, port: number): string {
  return `${host.includes(":") ? `[${host}]` : host}:${port}`;
}

export function challengeConnectionExamples(
  host: string,
  port: number,
): readonly ConnectionExample[] {
  const destination = `${shellQuote(host)} ${port}`;
  const publicAuthority = authority(host, port);
  return [
    {
      label: "netcat",
      command: `{ printf 'AINIGMA/1 %s\\n' "$AINIGMA_TICKET"; cat; } | nc -N ${destination}`,
      note: "OpenBSD netcat's -N half-closes writes after Ctrl-D while output remains readable. The first returned line is the ingress OK response.",
    },
    {
      label: "Ncat",
      command: `{ printf 'AINIGMA/1 %s\\n' "$AINIGMA_TICKET"; cat; } | ncat ${destination}`,
      note: "Use the same raw handshake when Ncat is available instead of traditional nc.",
    },
    {
      label: "pwntools",
      command: `from pwn import remote\nimport os\n\nio = remote(${JSON.stringify(host)}, ${port})\nio.sendline(b"AINIGMA/1 " + os.environ["AINIGMA_TICKET"].encode())\nassert io.recvline() == b"OK\\n"\nio.interactive()`,
      note: "Read the success line before sending challenge traffic so it cannot be mistaken for backend output.",
    },
    // {
    //   label: "curl (HTTP backends only)",
    //   command: `printf 'proxy-user = "ticket:%s"\\n' "$AINIGMA_TICKET" | \\\n  curl --config - --proxytunnel --proxy ${shellQuote(`http://${publicAuthority}`)} ${shellQuote(`http://${publicAuthority}/`)}`,
    //   note: "This sends HTTP inside the established tunnel. Do not use an https:// URL unless the challenge backend itself speaks TLS. (wip)",
    // },
  ];
}
