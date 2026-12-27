// Where a guest finds the Mac's printer (ADR-0293).
public enum GuestPrinterAddress {
    // The guest's own loopback, where the agent listens (osmates-agent's printer/door.rs).
    public static let host = "127.79.83.53"
    public static let port: UInt16 = 631
    public static let path = "/ipp/print"
    // Windows keeps it as the device's container, by which the printer is found under any name. Every machine's is the
    // same, so that a clone's is found too.
    public static let uuid = "eb88cf23-5cb7-4fdd-82d7-6ca342e499b4"
    public static let url = "http://\(host):\(port)\(path)"
}

// The Mac's printer in Windows, added by its address on the in-box Microsoft IPP Class Driver (ADR-0293).
public enum WindowsPrinter {
    public static let limit = Duration.seconds(60)
    // The look's answer that Windows doesn't have the printer.
    public static let missing: Int32 = 3
    static let kept = "OSMATES_PRINTER"

    // The print panel is on the machine's window, so one without a display has none.
    static func takes(system: GuestOperatingSystem?, hasDisplay: Bool) -> Bool {
        system == .windows && hasDisplay
    }

    public static let look = machine(#"if (@(Ours).Count -eq 0) { exit 3 }"#)
    public static let add = machine(
        #"if (@(Ours).Count -eq 0) { Add-Printer -IppURL '\#(GuestPrinterAddress.url)' -ErrorAction Stop }"#)
    public static let remove = machine("Ours | Remove-Printer -ErrorAction Stop")

    // Writes the name of the signed-in person's default printer.
    public static func defaultPrinter(of user: String) -> GuestCommand {
        desktop(
            "$name = (Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object Default).Name; Say $name $false",
            user: user)
    }

    // Windows makes a printer it adds the default, maybe a moment later. The name goes as a variable, never into the script.
    public static func keepDefault(_ name: String, of user: String) -> GuestCommand {
        desktop(
            """
            for ($look = 0; $look -lt 5; $look++) {
              $printer = Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object Name -eq $env:\(kept)
              if ($printer -and -not $printer.Default) {
                $result = Invoke-CimMethod -InputObject $printer -MethodName SetDefaultPrinter -ErrorAction Stop
                if ($result.ReturnValue -ne 0) { throw "SetDefaultPrinter returned $($result.ReturnValue)" }
              }
              Start-Sleep -Seconds 1
            }
            """, user: user, environment: [kept: name])
    }

    private static func machine(_ body: String) -> GuestCommand {
        GuestCommand(
            GuestCommand.powerShell(script(body), program: WindowsGuestTool.powerShell.path),
            environment: WindowsGuestTool.environment, timeout: limit)
    }

    private static func desktop(_ body: String, user: String, environment: [String: String] = [:]) -> GuestCommand {
        GuestCommand(
            GuestCommand.powerShell(script(body), program: WindowsGuestTool.powerShell.path), environment: environment,
            user: user, timeout: limit, runsOnDesktop: true)
    }

    // Windows takes the printer's UUID for its device's container and names its port in the device's ID, so the printer
    // is found whatever name a person gave it.
    private static func script(_ body: String) -> String {
        """
        function Say([string] $text, [bool] $isError = $true) {
          $bytes = [Text.Encoding]::UTF8.GetBytes($text)
          $out = if ($isError) { [Console]::OpenStandardError() } else { [Console]::OpenStandardOutput() }
          $out.Write($bytes, 0, $bytes.Length)
          $out.Flush()
        }
        function Ours {
          foreach ($device in Get-PnpDevice -Class Printer -ErrorAction SilentlyContinue) {
            $container = (Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName DEVPKEY_Device_ContainerId).Data
            if ("$container".Trim('{}') -eq '\(GuestPrinterAddress.uuid)') {
              $port = $device.InstanceId.Split('\\')[-1]
              Get-Printer | Where-Object PortName -eq $port
            }
          }
        }
        try {
        \(body)
        } catch {
          Say $_.Exception.Message
          exit 1
        }
        exit 0
        """
    }
}
