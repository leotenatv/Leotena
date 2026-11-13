-- AlterTable
ALTER TABLE "Device" ADD COLUMN "reminderExpiringFor" TIMESTAMP(3);
ALTER TABLE "Device" ADD COLUMN "reminderExpiredFor" TIMESTAMP(3);
ALTER TABLE "Device" ADD COLUMN "lastReminderAt" TIMESTAMP(3);

-- AlterTable
ALTER TABLE "Setting" ADD COLUMN "autoReminders" BOOLEAN NOT NULL DEFAULT false;
