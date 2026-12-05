# WOS Machine 19 Calendar Configuration Draft

> Draft only. Do not create this machine in Production until the Owner
> explicitly authorizes the Production release and supplies the real business
> start date and final production personnel.

```yaml
machineCode: "19"
machineName: "19号机"
isActive: true
timezone: "Asia/Shanghai"
capacitySource: "MANUAL_ESTIMATE"
capacityPerHour: 50
workingDays:
  monday: true
  tuesday: true
  wednesday: true
  thursday: true
  friday: true
  saturday: true
  sunday: false
windows:
  monday:
    - "07:30-11:45"
    - "13:45-17:30"
  tuesday:
    - "07:30-11:45"
    - "13:45-17:30"
  wednesday:
    - "07:30-11:45"
    - "13:45-17:30"
  thursday:
    - "07:30-11:45"
    - "13:45-17:30"
  friday:
    - "07:30-11:45"
    - "13:45-17:30"
  saturday:
    - "07:30-11:45"
    - "13:45-17:30"
  sunday: []
```

Expected planning basis:

```ini
ORDER_QUANTITY=3500
CAPACITY_PER_HOUR=50
EFFECTIVE_MINUTES_PER_FULL_DAY=480
EFFECTIVE_HOURS_PER_FULL_DAY=8
REQUIRED_EFFECTIVE_MINUTES=4200
REQUIRED_EFFECTIVE_HOURS=70
EXAMPLE_WORKING_DAYS=9
EXAMPLE_SEGMENTS=18
EXAMPLE_FINAL_WORKDAY_END=15:30
```

Owner inputs still required before a real production schedule:

- real first working date and local start time;
- actual primary producer;
- actual assistants, if any;
- any separately approved holiday, shutdown, overtime or night-shift change.
