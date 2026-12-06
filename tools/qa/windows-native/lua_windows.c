#include <fcntl.h>
#include <io.h>
#include <stdio.h>

#define main lua_cli_main
#include "lua.c"
#undef main

int main(int argc, char **argv)
{
    int input = _fileno(stdin);
    int output = _fileno(stdout);

    /* Keep redirected policy records byte-for-byte. Windows console streams
       retain their standard text behavior. */
    if ((input >= 0 && !_isatty(input) && _setmode(input, _O_BINARY) < 0)
        || (output >= 0 && !_isatty(output) && _setmode(output, _O_BINARY) < 0)) {
        fputs("Lua could not set binary mode for redirected streams.\n", stderr);
        return 1;
    }
    return lua_cli_main(argc, argv);
}
