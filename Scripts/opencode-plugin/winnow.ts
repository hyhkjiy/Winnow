// winnow-managed-opencode-plugin
import { spawn } from "node:child_process"
import { existsSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

function resolveHookBinary(): string | null {
  const candidates = [
    process.env.WINNOW_HOOK_BIN,
    join(homedir(), "Library/Application Support/Winnow/bin/winnow-hook"),
    "/Applications/Winnow.app/Contents/MacOS/Winnow",
  ]
  for (const candidate of candidates) {
    if (candidate && existsSync(candidate)) {
      return candidate
    }
  }
  return null
}

function emit(eventName: string, payload: Record<string, unknown>): void {
  try {
    if (typeof payload.sessionID !== "string" || !payload.sessionID.trim()) {
      return
    }
    const bin = resolveHookBinary()
    if (!bin) return

    const child = spawn(
      bin,
      ["--ingest-hook", "--source", "opencode", "--event", eventName],
      { stdio: ["pipe", "ignore", "ignore"] },
    )
    child.on("error", () => {})
    if (child.stdin) {
      child.stdin.on("error", () => {})
      child.stdin.end(JSON.stringify(payload))
    }
    child.unref()
  } catch {
    // Fail-open: never interfere with OpenCode execution.
  }
}

export const WinnowPlugin = async () => {
  return {
    "chat.message": async (input: { sessionID?: string } | undefined) => {
      if (input?.sessionID) {
        emit("chat.message", { sessionID: input.sessionID })
      }
    },
    event: async ({
      event,
    }: {
      event?: { type?: string; properties?: Record<string, any> }
    }) => {
      const type = event?.type
      const props = event?.properties
      if (!type || !props) return

      switch (type) {
        case "permission.asked":
          emit(type, {
            sessionID: props.sessionID,
            id: props.id,
            permission: props.permission,
          })
          break
        case "permission.replied":
          emit(type, {
            sessionID: props.sessionID,
            requestID: props.requestID,
          })
          break
        case "question.asked":
          emit(type, {
            sessionID: props.sessionID,
            id: props.id,
            header: Array.isArray(props.questions)
              ? props.questions[0]?.header
              : undefined,
          })
          break
        case "question.replied":
        case "question.rejected":
          emit(type, {
            sessionID: props.sessionID,
            requestID: props.requestID,
          })
          break
        case "session.status":
          if (props.status?.type === "busy") {
            emit(type, {
              sessionID: props.sessionID,
              statusType: "busy",
            })
          }
          break
        case "session.idle":
          emit(type, {
            sessionID: props.sessionID,
          })
          break
        case "session.error":
          emit(type, {
            sessionID: props.sessionID,
            errorName: props.error?.name,
          })
          break
      }
    },
  }
}
