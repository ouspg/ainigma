export interface ConnectionExample {
  readonly label: string;
  readonly command: string;
  readonly note: "netcat" | "ncat" | "pwntools";
}

function shellQuote(value: string): string {
  return `'${value.replaceAll("'", `'"'"'`)}'`;
}

/** Build ticket-free commands for a ready remote assignment instance. */
export function challengeConnectionExamples(
  host: string,
  port: number,
): readonly ConnectionExample[] {
  const destination = `${shellQuote(host)} ${port}`;
  return [
    {
      label: "netcat",
      command: `{ printf 'AINIGMA/1 %s\\n' "$AINIGMA_TICKET"; cat; } | nc -N ${destination}`,
      note: "netcat",
    },
    {
      label: "Ncat",
      command: `{ printf 'AINIGMA/1 %s\\n' "$AINIGMA_TICKET"; cat; } | ncat ${destination}`,
      note: "ncat",
    },
    {
      label: "pwntools",
      command: `from pwn import remote\nimport os\n\nio = remote(${JSON.stringify(host)}, ${port})\nio.sendline(b"AINIGMA/1 " + os.environ["AINIGMA_TICKET"].encode())\nassert io.recvline() == b"OK\\n"\nio.interactive()`,
      note: "pwntools",
    },
    // {
    //   label: "curl (HTTP backends only)",
    //   command: `printf 'proxy-user = "ticket:%s"\\n' "$AINIGMA_TICKET" | \\\n  curl --config - --proxytunnel --proxy ${shellQuote(`http://${publicAuthority}`)} ${shellQuote(`http://${publicAuthority}/`)}`,
    //   note: "This sends HTTP inside the established tunnel. Do not use an https:// URL unless the challenge backend itself speaks TLS. (wip)",
    // },
  ];
}
