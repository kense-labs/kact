# KAct development dashboard

The embedded Web UI opens the development workspace directly. The resource
list and logs remain available. There is no activity bar or saved view selector.
The CLI and control API are independent of this UI selection.

The KUI web renderer supplies the button variants, input and search fields,
and button dimensions for the embedded HTML and JavaScript templates.
KAct implements layout and interaction in the dashboard. Normal builds only
need K because the generated prefixes are checked in.

To refresh the bindings after a KUI update, use a Rust 2024 toolchain and run
the following from the KAct root with the KUI checkout beside it.

```sh
KUI_DIR=../KUI bash scripts/kui_web.sh
k build tests/test_dev_engine.k --offline --locked -o build/test_dev_engine
build/test_dev_engine
```

Review changes to src/interfaces/kui_web.k together with the renderer. Keep
the full template attributes in the K source, including translated labels,
keyboard handling, and the log and resource filters.
