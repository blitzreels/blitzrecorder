param([Parameter(Mandatory)][string]$Ready)\n\n$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = [System.Windows.Forms.Form]::new()
$form.Text = "BlitzRecorder capture check"
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.Location = [System.Drawing.Point]::new(0, 0)
$form.ClientSize = [System.Drawing.Size]::new(640, 360)
$form.BackColor = [System.Drawing.Color]::FromArgb(26, 169, 117)
$tile = [System.Windows.Forms.Panel]::new()
$tile.Size = [System.Drawing.Size]::new(100, 50)
$tile.Location = [System.Drawing.Point]::new(0, 20)
$tile.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($tile)
$timer = [System.Windows.Forms.Timer]::new()
$timer.Interval = 35
$timer.Add_Tick({ $tile.Left = ($tile.Left + 9) % 540 })
$second = [System.Windows.Forms.Form]::new()
$second.Text = "BlitzRecorder second check"
$second.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$second.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$second.Location = [System.Drawing.Point]::new(645, 0)
$second.ClientSize = [System.Drawing.Size]::new(240, 320)
$second.BackColor = [System.Drawing.Color]::FromArgb(20, 26, 236)
$form.Add_Shown({
    $second.Show()
    $second.Refresh()
    $form.Activate()
    $form.Refresh()
    [IO.File]::WriteAllText($Ready, [string]$form.Handle)
})
$timer.Start()
try {
    [System.Windows.Forms.Application]::Run($form)
} finally {
    $timer.Dispose()
    $second.Dispose()
    $form.Dispose()
}
