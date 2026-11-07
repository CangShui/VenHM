/* Runs the production QuickJS core and HTML engine without UI, network or accounts. */
#include <stdio.h>
#include <stdlib.h>
#include "quickjs.h"

static int evaluate_file(JSContext *ctx, const char *path, int print_result) {
  FILE *file = fopen(path, "rb");
  if (!file) { fprintf(stderr, "Cannot open fixture file\n"); return 1; }
  fseek(file, 0, SEEK_END);
  long length = ftell(file);
  rewind(file);
  if (length < 0) { fclose(file); return 1; }
  char *data = malloc((size_t)length + 1);
  if (!data) { fclose(file); return 1; }
  size_t count = fread(data, 1, (size_t)length, file);
  fclose(file);
  if (count != (size_t)length) { free(data); return 1; }
  data[count] = '\0';
  JSValue value = JS_Eval(ctx, data, count, path, JS_EVAL_TYPE_GLOBAL);
  free(data);
  int failed = JS_IsException(value);
  if (failed) {
    JSValue error = JS_GetException(ctx);
    const char *message = JS_ToCString(ctx, error);
    fprintf(stderr, "%s\n", message ? message : "QuickJS fixture failed");
    JS_FreeCString(ctx, message);
    JS_FreeValue(ctx, error);
  } else if (print_result) {
    const char *text = JS_ToCString(ctx, value);
    printf("%s\n", text ? text : "null");
    JS_FreeCString(ctx, text);
  }
  JS_FreeValue(ctx, value);
  return failed;
}

int main(int argc, char **argv) {
  if (argc != 4) { fprintf(stderr, "Usage: reader_html_benchmark init.js html_engine.js fixture.js\n"); return 1; }
  JSRuntime *runtime = JS_NewRuntime();
  if (!runtime) { return 1; }
  JSContext *ctx = JS_NewContext(runtime);
  if (!ctx) { JS_FreeRuntime(runtime); return 1; }
  const char shim[] = "globalThis.sendMessage = () => null;";
  JSValue value = JS_Eval(ctx, shim, sizeof(shim) - 1, "<fixture-host>", JS_EVAL_TYPE_GLOBAL);
  JS_FreeValue(ctx, value);
  int failed = evaluate_file(ctx, argv[1], 0) || evaluate_file(ctx, argv[2], 0) ||
    evaluate_file(ctx, argv[3], 1);
  JS_FreeContext(ctx);
  JS_FreeRuntime(runtime);
  return failed;
}
