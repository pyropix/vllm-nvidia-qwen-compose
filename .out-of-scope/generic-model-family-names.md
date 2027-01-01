# Generic model family names in descriptive text

The project's descriptive text names the model families it serves ("Qwen3.x and Qwen4"). It does not shorten them to a generic "Qwen".

## Why this is out of scope

The names tell readers at a glance what is supported. That was the aim of #51, and a generic "Qwen" would undo it.

The cost is that serving a new family means editing each place that lists them: the README title and introduction, the agent instructions, and the pi extension's provider name and package description. One can be missed, as happened with the pi extension before #55. There are only a few such strings and new families are rare, so that cost is acceptable.

## Prior requests

- #57: "Decide whether descriptive text should keep listing the Qwen model families by hand"
