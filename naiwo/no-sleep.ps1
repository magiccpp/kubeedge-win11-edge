# Edge node must stay up: no sleep, no hibernate, closing the lid does nothing (AC and battery).
powercfg /change standby-timeout-ac 0; powercfg /change standby-timeout-dc 0
powercfg /change hibernate-timeout-ac 0; powercfg /change hibernate-timeout-dc 0
powercfg /setacvalueindex scheme_current sub_buttons lidaction 0
powercfg /setdcvalueindex scheme_current sub_buttons lidaction 0
powercfg /setactive scheme_current
"--- lid close action (0 = do nothing)"; powercfg /qh scheme_current sub_buttons lidaction | Select-String 'Current'
"--- sleep after (0 = never)"; powercfg /q scheme_current sub_sleep standbyidle | Select-String 'Current'
"--- hibernate after"; powercfg /q scheme_current sub_sleep hibernateidle | Select-String 'Current'
"--- available sleep states"; powercfg /a
