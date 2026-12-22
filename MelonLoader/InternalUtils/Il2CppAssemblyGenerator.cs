#if NET6_0_OR_GREATER
using MelonLoader.Modules;
using System;
using System.Diagnostics;
using System.IO;
using MelonLoader.Resolver;
using MelonLoader.Utils;

namespace MelonLoader.InternalUtils
{
    internal static class Il2CppAssemblyGenerator
    {
        public static readonly MelonModule.Info moduleInfo = new MelonModule.Info(
            $"{MelonEnvironment.GameRootDirectory}{Path.DirectorySeparatorChar}MelonLoader{Path.DirectorySeparatorChar}Dependencies{Path.DirectorySeparatorChar}Il2CppAssemblyGenerator{Path.DirectorySeparatorChar}Il2CppAssemblyGenerator.dll"
            , () => !MelonUtils.IsGameIl2Cpp());

        internal static bool Run()
        {
            // 生成器依赖（Cpp2IL.Core、Il2CppInterop 等）位于它自己的目录
            string moduleDir = Path.GetDirectoryName(moduleInfo.fullPath);
            if (!string.IsNullOrEmpty(moduleDir))
                MelonAssemblyResolver.AddSearchDirectory(moduleDir);

            var module = MelonModule.Load(moduleInfo);
            if (module == null)
                return true;

            MelonLogger.MsgDirect("Loading Il2CppAssemblyGenerator...");
            if (MelonUtils.IsWindows)
            {
                IntPtr windowHandle = Process.GetCurrentProcess().MainWindowHandle;
                BootstrapInterop.DisableCloseButton(windowHandle);
            }
            var ret = module.SendMessage("Run");
            
            if (MelonUtils.IsWindows)
            {
                IntPtr windowHandle = Process.GetCurrentProcess().MainWindowHandle;
                BootstrapInterop.EnableCloseButton(windowHandle);
            }
            return ret is 0;
        }
    }
}
#endif