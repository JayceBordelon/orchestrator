# The 30 tests that are ignored, and why

They would fail since the first commit of the fork (its message names the 30). None of them fails because of a fault in today's behavior. No expected value was changed.

- **A** The local sidebar lists agents only, the list of spaces was removed on purpose (`render_sidebar` in src/client/shell/sidebar.rs). The code for several machines (src/client/shell/endpoint_sidebar.rs) still has one.
- **B** The sidebar stands at the right side, not at the left.
- **C** Remote install is disabled on purpose (`DISTRIBUTION_ENABLED` in src/fork_identity.rs), there is no release channel.

What is proven: C by running both with the switch on. B and A by reading the test and the code it fails in. `federated_client` was only read, its other causes were not excluded by a run.

They are marked `#[ignore]` with their letter (master's choice), so any other failure is seen at once, and the summary counts them as skipped. Run them with `cargo nextest run --run-ignored only`.

| test | cause | why |
|---|---|---|
| `client::shell::tests::agents_worktrees_notifications::desktop_workspace_navigation_reveals_overflowing_selection` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::duplicate_repo_parent_drag_does_not_target_its_own_move_block` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::duplicate_repo_parents_remain_visible_and_focusable_when_collapsed` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::grouped_worktrees_render_parent_branch_and_indented_child` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::mouse_hits_use_stable_workspace_tab_and_pane_ids` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::navigate_mode_selects_workspace_locally_then_focuses_by_stable_id` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::workspace_click_waits_for_release_and_drag_reorders_by_stable_id` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::workspace_drag_moves_parent_worktree_as_one_block_and_rejects_child` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::agents_worktrees_notifications::workspace_state_text_does_not_stack_terminal_faint` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::chrome_context::client_owned_sidebar_dividers_resize_live` | B | It drags the divider of a left sidebar: at the right side the width counts from the other edge (36, not 32). |
| `client::shell::tests::chrome_context::context_menus_capture_stable_targets_and_route_actions` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::chrome_context::focused_workspace_change_reveals_new_workspace_in_full_sidebar` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::sidebar_toggle_remains_clickable_with_overflowing_agents` | A | The agents alone do not overflow in the taller panel, so there is no scrollbar to click beside. |
| `client::shell::tests::endpoints::workspace_navigation::accepted_local_navigation_keeps_highlight_until_authoritative_focus` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::cancelled_close_does_not_restore_an_older_navigation_highlight` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::coalesced_navigation_focus_does_not_leave_a_permanent_highlight` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::direct_agent_focus_repaints_when_releasing_a_workspace_highlight` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::directional_pane_focus_releases_an_accepted_workspace_highlight` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::failed_local_navigation_releases_only_its_own_highlight` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::local_navigation_highlight_stays_visible_with_terminal_theme` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::navigation_highlight_ends_for_noop_focus_and_focused_creation` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::navigation_highlight_requires_enqueued_focus_and_yields_to_new_intent` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::endpoints::workspace_navigation::pending_navigation_highlight_does_not_survive_identity_changes` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::graphics::endpoint_notice_and_multiline_diagnostic_cover_the_actual_rows` | B | Its notice and its fixed rectangle at the right edge are over the pane only with a left sidebar. |
| `client::shell::tests::input_domain::client_shell_graphics_follow_final_shell_origin_and_local_overlay_visibility` | B | It expects the pane at column 27, right of a left sidebar of 26. |
| `client::shell::tests::popup_focus_projection::desktop_composition_keeps_shell_outside_origin_relative_surface` | A | It looks for, clicks or drags a workspace in the list. |
| `client::shell::tests::popup_focus_projection::sidebar_scrollbars_use_proportional_shared_geometry_and_drag` | A | It looks for, clicks or drags a workspace in the list. |
| `remote::attach::tests::resolve_install_source_uses_override_binary_without_temporary_cleanup` | C | It installs on a remote host. With `DISTRIBUTION_ENABLED` true it passes (tried). |
| `client_mode federated_client_starts_without_local_and_survives_its_restart` | A | It waits for a workspace's label on screen, which stood in the list. Everything before passes. |
| `machine_setup machine_setup_old_install_requires_one_explicit_stop_approval` | C | It installs on a remote host. With `DISTRIBUTION_ENABLED` true it passes (tried). |

# What is known and stays

A connection that its opener gives to another process can count as the opener's, when every end is shut before the runtime looks or the opener uses it right after (`src/peer.rs`, `docs/who-answers.md`). macOS names only who used the other end last. Linux names who connected and nobody else, so there a connection that was given away always counts as its opener's, and the two tests run on macOS only. It stays because it needs the opener to help, and whoever helps could send the request itself. Both ends are looked at for every request and for every message of a client, and what is seen of it is refused (`a_connection_that_was_handed_over_has_the_rights_of_neither_alone`, `a_client_connection_that_another_process_speaks_on_is_closed`).

`the_hook_of_before_still_reports_from_its_pane` fails now and then under load (2 of 20 runs at load 33 to 41, 8 of 8 alone). Its cause is not found. Tests that measure time count only when they run alone at low load.
