# Frontend

A G2 smart glasses app built with [even-toolkit](https://www.npmjs.com/package/even-toolkit).

## Development

```bash
npm install
npm run dev
```

Open [http://localhost:5173](http://localhost:5173) in your browser.

## Test with Simulator

```bash
npx @evenrealities/evenhub-simulator@latest http://localhost:5173
```

## Build for Even Hub

From the repo root:

```sh
deploy/pack-ehpk.sh [output-path]
```

The output defaults to `./claude-code-g2.ehpk` in the caller's working directory.
See [the deployment guide](../deploy/README.md#even-hub-package-ehpk) for the
network whitelist, Connect setup, and manual publishing steps.
