#:property TargetFramework=net10.0

using System.ComponentModel;
using System.Diagnostics;

if (args.Length == 0 || args[0] is not ("init" or "install" or "update" or "compile"))
{
    Console.Error.WriteLine("Usage: apm-runner.cs <init|install|update|compile> [--global] [APM options]");
    return 2;
}

string command = args[0];
bool global = args.Length > 1 && args[1] == "--global";
string workingDirectory = Environment.CurrentDirectory;

if (command == "init" && global)
{
    string? configuredHome = Environment.GetEnvironmentVariable("APM_HOME");
    string apmHome = string.IsNullOrWhiteSpace(configuredHome)
        ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".apm")
        : Path.GetFullPath(configuredHome);

    if (File.Exists(Path.Combine(apmHome, "apm.yml")))
    {
        Console.Error.WriteLine($"APM manifest already exists in {apmHome}");
        return 1;
    }

    Directory.CreateDirectory(apmHome);
    workingDirectory = apmHome;
}

var startInfo = new ProcessStartInfo
{
    FileName = "apm",
    WorkingDirectory = workingDirectory,
    UseShellExecute = false,
};
startInfo.ArgumentList.Add(command);
if (global && command != "init")
{
    startInfo.ArgumentList.Add("--global");
}

foreach (string argument in args.Skip(global ? 2 : 1))
{
    startInfo.ArgumentList.Add(argument);
}

if (command != "init")
{
    startInfo.Environment["APM_NO_SCRIPTS"] = "1";
}

try
{
    using Process process = Process.Start(startInfo)
        ?? throw new InvalidOperationException("Failed to start APM.");
    process.WaitForExit();
    return process.ExitCode;
}
catch (Win32Exception error)
{
    Console.Error.WriteLine($"Failed to start APM: {error.Message}");
    return 1;
}
