import { lua } from "@/bridge"

const BUTTON_ID = "llmdrive.settings"
const COMPONENT_PATH = "/ui/ui-vue/mods/llmdrive/LlmDriveSettings.vue"

export async function onLoad() {
  const result = await lua.extensions.ui_pause_actions.registerModButton({
    id: BUTTON_ID,
    tabId: "mods",
    label: "LLM Drive",
    icon: "wrench",
    componentName: COMPONENT_PATH,
  })

  if (!result?.success) {
    console.error("[LLM Drive] Failed to register the pause-menu button", result?.reason)
  }
}

export async function onUnload() {
  const result = await lua.extensions.ui_pause_actions.unregisterModButton(BUTTON_ID)

  if (!result?.success && result?.reason !== "not_found") {
    console.error("[LLM Drive] Failed to unregister the pause-menu button", result?.reason)
  }
}
