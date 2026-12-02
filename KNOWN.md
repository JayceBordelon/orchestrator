# The two tests that are ignored, and why

They would fail since the first commit of the fork. Neither fails because of a fault in today's behavior. No expected value was changed.

- **C** Remote install is disabled on purpose (`DISTRIBUTION_ENABLED` in src/fork_identity.rs), there is no release channel.

What is proven: C by running both with the switch on.

They are marked `#[ignore]` with their letter, so any other failure is seen at once, and the summary counts them as skipped. Run them with `cargo nextest run --run-ignored only`. The 28 tests of causes A and B tested the terminal view and went with it.

| test | cause | why |
|---|---|---|
| `remote::attach::tests::resolve_install_source_uses_override_binary_without_temporary_cleanup` | C | It installs on a remote host. With `DISTRIBUTION_ENABLED` true it passes (tried). |
| `machine_setup machine_setup_old_install_requires_one_explicit_stop_approval` | C | It installs on a remote host. With `DISTRIBUTION_ENABLED` true it passes (tried). |

# What is known and stays

A connection that its opener gives to another process can count as the opener's, when every end is shut before the runtime looks or the opener uses it right after (`src/peer.rs`, `docs/who-answers.md`). macOS names only who used the other end last. Linux names who connected and nobody else, so there a connection that was given away always counts as its opener's, and the two tests run on macOS only. It stays because it needs the opener to help, and whoever helps could send the request itself. Both ends are looked at for every request and for every message of a client, and what is seen of it is refused (`a_connection_that_was_handed_over_has_the_rights_of_neither_alone`, `a_client_connection_that_another_process_speaks_on_is_closed`).

`the_hook_of_before_still_reports_from_its_pane` fails now and then under load (2 of 20 runs at load 33 to 41, 8 of 8 alone). Its cause is not found. Tests that measure time count only when they run alone at low load.
