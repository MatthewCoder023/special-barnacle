# Rules for the UI

Use these rules when building the app to create polished, restrained UI motion.

1. Prioritize functional behavior first. Animation must clarify a state change, not replace feedback or functionality.

2. Use these default motion values:
   - Standard duration: 150–250 ms
   - Entrances: ease-out
   - Object movement: ease-in-out
   - Exits: approximately 20% faster than entrances

3. Menus and dropdowns must:
   - Animate from opacity `0` and scale `0.95` to their final state.
   - Open from the triggering control using the correct `transform-origin`.
   - Exit back toward the trigger.
   - Stagger menu or list items by about 30 ms.

4. Buttons must scale to `0.97` while pressed and return immediately on release.

5. Toggles and sliders must:
   - Track the pointer directly while dragged.
   - Never lag behind the pointer due to tweening.
   - Use a subtle area-preserving stretch while the knob moves.

6. Use a quick pulse only to confirm successful selection, save, or completion. Do not pulse decorative elements.

7. For card, panel, and object movement:
   - Prefer transforms and opacity for performance.
   - Use subtle ease-in-out motion.
   - Use a slight curved path for larger floating-object moves where appropriate.

8. Popovers, tooltips, and dialogs must:
   - Enter from their trigger.
   - Exit toward their trigger.
   - Start at scale `0.95`.
   - Maintain correct keyboard focus and Escape/outside-click behavior.

9. Do not use bounce, overshoot, or playful spring effects for ordinary app UI such as menus, form controls, navigation, or dialogs.

10. When changing content or status:
    - Overlap outgoing and incoming states slightly.
    - Never show a blank intermediate frame.
    - Crossfade icon changes with subtle opacity, scale, and optional blur.

11. Use masks, clipping, or gradual reveals for content and color transitions instead of abrupt replacements.

12. For expanded cards or detail panels:
    - Reuse the same element identity/layout whenever possible.
    - Animate it continuously from compact to expanded state.
    - Do not replace it with a visually disconnected new component.

13. Drag interactions may rubber-band slightly beyond their allowed bounds, then return smoothly on release.

14. Respect accessibility:
    - Implement `prefers-reduced-motion` support.
    - Reduce motion to short fades or instant state changes when requested.
    - Do not communicate important information through motion alone.
    - Preserve keyboard navigation, focus management, and screen-reader semantics.

15. Handle interrupted interactions correctly:
    - Rapid clicks, repeated opens/closes, navigation, and network delays must not leave UI stuck in an incorrect state.
    - Tie success animations to actual successful operations, not arbitrary timers.

16. Keep motion purposeful, fast, subtle, and consistent across the app. If an animation does not improve clarity, remove it.
